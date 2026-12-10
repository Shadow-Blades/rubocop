# frozen_string_literal: true

RSpec.describe RuboCop::GitWorktree, :isolated_environment do
  def setup_git_repo(root)
    FileUtils.mkdir_p(File.join(root, '.git'))
  end

  def setup_linked_worktree(main_root, worktree_root, name: 'wt')
    gitdir = File.join(main_root, '.git', 'worktrees', name)
    FileUtils.mkdir_p(gitdir)
    FileUtils.mkdir_p(worktree_root)
    File.write(File.join(worktree_root, '.git'), "gitdir: #{gitdir}\n")
    File.write(File.join(gitdir, 'commondir'), "../..\n")
  end

  def in_worktree(dir)
    Dir.chdir(dir) do
      RuboCop::PathUtil.reset_pwd
      RuboCop::ConfigLoader.default_configuration = nil
      RuboCop::ResultCache.reset_config_cache
      yield File.realpath(dir)
    end
  ensure
    RuboCop::PathUtil.reset_pwd
    RuboCop::ConfigLoader.default_configuration = nil
    RuboCop::ResultCache.reset_config_cache
  end

  def sample_file_in(dir)
    File.join(dir, 'lib', 'sample.rb')
  end

  def build_result_cache(file, cache_dir, options = {})
    config_store = RuboCop::ConfigStore.new
    config = config_store.for_pwd
    cops = RuboCop::Cop::Registry.all.select { |c| c.cop_name == 'Style/FrozenStringLiteralComment' }
    team = RuboCop::Cop::Team.mobilize(cops, config, options)
    RuboCop::ResultCache.new(file, team, options, config_store, cache_dir)
  end

  def inspect_and_save(file, cache_dir, options = {})
    config_store = RuboCop::ConfigStore.new
    config = config_store.for_pwd
    cops = RuboCop::Cop::Registry.all.select { |c| c.cop_name == 'Style/FrozenStringLiteralComment' }
    team = RuboCop::Cop::Team.mobilize(cops, config, options)
    source = RuboCop::ProcessedSource.from_file(file, config.target_ruby_version)
    offenses = team.investigate(source).offenses
    RuboCop::ResultCache.new(file, team, options, config_store, cache_dir).save(offenses)
  end

  let(:base_dir) { File.realpath(Dir.pwd) }
  let(:main_repo) { File.join(base_dir, 'main_repo') }
  let(:linked_worktree) { File.join(base_dir, 'linked_worktree') }
  let(:other_repo) { File.join(base_dir, 'other_repo') }
  let(:cache_dir) { File.join(base_dir, 'cache') }

  before do
    setup_git_repo(main_repo)
    setup_linked_worktree(main_repo, linked_worktree)
    setup_git_repo(other_repo)
    [main_repo, linked_worktree, other_repo].each do |repo|
      FileUtils.mkdir_p(File.join(repo, 'lib'))
    end
  end

  describe '.info_for and Info#canonicalize' do
    it 'shares the same common_id between the main repo and a linked worktree' do
      main_info = described_class.info_for(File.join(main_repo, 'lib', 'sample.rb'))
      wt_info = described_class.info_for(File.join(linked_worktree, 'lib', 'sample.rb'))

      expect(wt_info.common_id).to eq(main_info.common_id)
    end

    it 'produces identical canonical keys for matching relative file paths' do
      main_key = described_class.canonical_file_key(File.join(main_repo, 'lib', 'sample.rb'))
      wt_key = described_class.canonical_file_key(File.join(linked_worktree, 'lib', 'sample.rb'))

      expect(wt_key).to eq(main_key)
    end

    it 'supports relative gitdir entries inside a linked worktree .git file' do
      rel_wt = File.join(base_dir, 'rel_wt')
      FileUtils.mkdir_p(rel_wt)
      File.write(File.join(rel_wt, '.git'), "gitdir: ../main_repo/.git/worktrees/wt\n")

      expect(described_class.canonical_file_key(File.join(rel_wt, 'lib', 'sample.rb')))
        .to eq(described_class.canonical_file_key(File.join(main_repo, 'lib', 'sample.rb')))
    end

    it 'isolates distinct git repositories' do
      main_id = described_class.info_for(File.join(main_repo, 'lib', 'sample.rb')).common_id
      other_id = described_class.info_for(File.join(other_repo, 'lib', 'sample.rb')).common_id

      expect(other_id).not_to eq(main_id)
    end

    it 'returns nil outside a git repository' do
      plain_dir = File.join(base_dir, 'plain')
      FileUtils.mkdir_p(plain_dir)

      expect(described_class.info_for(File.join(plain_dir, 'sample.rb'))).to be_nil
    end
  end

  describe 'ResultCache integration across git worktrees' do
    let(:source_code) { "puts 'hello'\n" }
    let(:config_yaml) do
      <<~YAML
        AllCops:
          NewCops: enable
          Exclude:
            - 'vendor/**/*'
        Style/FrozenStringLiteralComment:
          Exclude:
            - 'tmp/**/*'
      YAML
    end

    before do
      [main_repo, linked_worktree, other_repo].each do |repo|
        File.write(File.join(repo, '.rubocop.yml'), config_yaml)
        File.write(File.join(repo, 'lib', 'sample.rb'), source_code)
      end
    end

    it 'hits the cache written in the main repo from a linked worktree' do
      in_worktree(main_repo) { |dir| inspect_and_save(sample_file_in(dir), cache_dir) }

      hit = in_worktree(linked_worktree) do |dir|
        build_result_cache(sample_file_in(dir), cache_dir).valid?
      end
      expect(hit).to be(true)
    end

    it 'rebinds cached offense source buffer names to the calling worktree file path' do
      in_worktree(main_repo) { |dir| inspect_and_save(sample_file_in(dir), cache_dir) }

      offenses = in_worktree(linked_worktree) do |dir|
        build_result_cache(sample_file_in(dir), cache_dir).load
      end
      expect(offenses.first.location.source_buffer.name).to eq(sample_file_in(linked_worktree))
    end

    it 'shares the cache even when -c passes an explicit worktree config path' do
      in_worktree(main_repo) do |dir|
        inspect_and_save(sample_file_in(dir), cache_dir, config: File.join(dir, '.rubocop.yml'))
      end

      hit = in_worktree(linked_worktree) do |dir|
        build_result_cache(sample_file_in(dir), cache_dir, config: '.rubocop.yml').valid?
      end
      expect(hit).to be(true)
    end

    it 'invalidates the cache when source content differs in the linked worktree' do
      in_worktree(main_repo) { |dir| inspect_and_save(sample_file_in(dir), cache_dir) }
      File.write(sample_file_in(linked_worktree), "puts 'changed'\n")

      hit = in_worktree(linked_worktree) do |dir|
        build_result_cache(sample_file_in(dir), cache_dir).valid?
      end
      expect(hit).to be(false)
    end

    it 'invalidates the cache when configuration differs in the linked worktree' do
      in_worktree(main_repo) { |dir| inspect_and_save(sample_file_in(dir), cache_dir) }
      File.write(File.join(linked_worktree, '.rubocop.yml'), "#{config_yaml}  Enabled: false\n")

      hit = in_worktree(linked_worktree) do |dir|
        build_result_cache(sample_file_in(dir), cache_dir).valid?
      end
      expect(hit).to be(false)
    end

    it 'never shares cached entries with a separate repository' do
      in_worktree(main_repo) { |dir| inspect_and_save(sample_file_in(dir), cache_dir) }

      hit = in_worktree(other_repo) do |dir|
        build_result_cache(sample_file_in(dir), cache_dir).valid?
      end
      expect(hit).to be(false)
    end
  end

  describe 'ResultCache.relevant_options_digest canonicalization' do
    it 'produces the same digest for worktree-local config and plugin paths' do
      FileUtils.mkdir_p(File.join(main_repo, 'custom'))
      FileUtils.mkdir_p(File.join(linked_worktree, 'custom'))
      File.write(File.join(main_repo, 'custom', 'ext.rb'), '')
      File.write(File.join(linked_worktree, 'custom', 'ext.rb'), '')

      main_digest = in_worktree(main_repo) do |dir|
        RuboCop::ResultCache.relevant_options_digest(
          config: File.join(dir, '.rubocop.yml'),
          require: ['./custom/ext.rb', 'rubocop-rspec']
        )
      end
      wt_digest = in_worktree(linked_worktree) do |dir|
        RuboCop::ResultCache.relevant_options_digest(
          config: File.join(dir, '.rubocop.yml'),
          require: ['./custom/ext.rb', 'rubocop-rspec']
        )
      end
      expect(wt_digest).to eq(main_digest)
    end
  end
end
