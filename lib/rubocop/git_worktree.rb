# frozen_string_literal: true

require 'digest/sha1'
require_relative 'git_worktree/info'

module RuboCop
  # Resolves Git worktree metadata directly from `.git` entries without spawning
  # subprocesses so ResultCache entries can be shared safely across worktrees of
  # the same repository.
  # @api private
  module GitWorktree
    PATH_OPTIONS = %i[config require plugin].freeze
    private_constant :PATH_OPTIONS

    class << self
      def info_for(path)
        return nil if path.nil? || path.empty?

        start_dir = start_directory(path)
        return nil unless start_dir

        cache_key = [start_dir, FileFinder.root_level]
        @cache ||= {}
        return @cache[cache_key] if @cache.key?(cache_key)

        info = discover_worktree(start_dir)
        # Only memoize discovered worktrees so tests that create a repository in an
        # existing directory within the same process are never pinned to nil.
        @cache[cache_key] = info if info
        info
      end

      def canonical_file_key(file)
        info_for(file)&.canonicalize(file) || file
      end

      def config_signature(file, config)
        worktree = info_for(file)
        return config.signature unless worktree && config.respond_to?(:cache_signature)

        config.cache_signature(worktree)
      end

      def canonicalize_options(options)
        path_keys = options.keys & PATH_OPTIONS
        return options if path_keys.empty?

        normalized = options.dup
        path_keys.each { |key| normalized[key] = canonicalize_option_value(key, options[key]) }
        normalized == options ? options : normalized
      end

      def reset!
        @cache = nil
      end

      private

      def canonicalize_option_value(key, value)
        case value
        when String
          canonicalize_option_path(key, value)
        when Array
          value.map { |item| item.is_a?(String) ? canonicalize_option_path(key, item) : item }
        else
          value
        end
      end

      def canonicalize_option_path(key, value)
        expanded = File.expand_path(value, PathUtil.pwd)
        return value unless key == :config || explicit_or_existing_path?(value, expanded)

        info_for(expanded)&.canonicalize(expanded) || value
      end

      def explicit_or_existing_path?(value, expanded)
        PathUtil.absolute?(value) || value.start_with?('.') || File.exist?(expanded)
      end

      def start_directory(path)
        expanded = File.expand_path(path)
        dir = File.directory?(expanded) ? expanded : File.dirname(expanded)
        dir = File.dirname(dir) while !File.directory?(dir) && dir != File.dirname(dir)
        return nil unless File.directory?(dir)

        File.realpath(dir)
      rescue SystemCallError
        nil
      end

      def discover_worktree(start_dir)
        stop_dir = resolved_root_level
        expanded_stop = FileFinder.root_level
        dir = start_dir

        loop do
          git_entry = File.join(dir, '.git')
          info = build_info(dir, git_entry) if File.exist?(git_entry)
          return info if info

          break if dir == stop_dir || dir == expanded_stop

          parent = File.dirname(dir)
          break if parent == dir

          dir = parent
        end
        nil
      end

      def resolved_root_level
        return nil unless FileFinder.root_level && File.exist?(FileFinder.root_level)

        File.realpath(FileFinder.root_level)
      rescue SystemCallError
        FileFinder.root_level
      end

      def build_info(worktree_dir, git_entry)
        common_dir = resolve_common_dir(worktree_dir, git_entry)
        return nil unless common_dir

        real_root = File.realpath(worktree_dir)
        expanded_root = File.expand_path(worktree_dir)
        # Map hex digits 0-9 to g-p so the 40-char repo ID survives alphabetic sanitization
        # in ResultCache.relevant_options_digest without collisions.
        common_id = Digest::SHA1.hexdigest(common_dir).tr('0-9', 'g-p')
        Info.new(
          root: real_root,
          expanded_root: expanded_root,
          common_dir: common_dir,
          common_id: common_id
        )
      rescue SystemCallError
        nil
      end

      def resolve_common_dir(worktree_dir, git_entry)
        return File.realpath(git_entry) if File.directory?(git_entry)
        return nil unless File.file?(git_entry)

        content = File.read(git_entry, encoding: Encoding::UTF_8)
        match = content.match(/\Agitdir:\s*([^\r\n]+)/)
        return nil unless match

        gitdir = File.expand_path(match[1].strip, worktree_dir)
        commondir_file = File.join(gitdir, 'commondir')
        if File.file?(commondir_file)
          raw_common = File.read(commondir_file, encoding: Encoding::UTF_8).strip
          File.realpath(File.expand_path(raw_common, gitdir))
        else
          File.realpath(gitdir)
        end
      end
    end
  end
end
