# frozen_string_literal: true

module RuboCop
  module GitWorktree
    # Canonical repository worktree identity for cache key normalization.
    # @api private
    Info = Struct.new(:root, :expanded_root, :common_dir, :common_id, keyword_init: true) do
      def contains?(path)
        return false unless path

        normalized = File.expand_path(path)
        within_root?(normalized) || within_root?(canonical_path(normalized))
      end

      def canonicalize(path)
        return nil unless path

        normalized = canonical_path(File.expand_path(path))
        rel = relative_to_root(normalized)
        return nil unless rel

        "git:#{common_id}:#{rel}"
      end

      private

      def within_root?(candidate)
        return false unless candidate

        matches_root?(candidate, root) ||
          (expanded_root != root && matches_root?(candidate, expanded_root))
      end

      def matches_root?(path, base)
        path == base || PathUtil.descendant_of?(path, base)
      end

      def canonical_path(expanded)
        return expanded if within_root?(expanded)

        dir = File.dirname(expanded)
        return expanded unless File.directory?(dir)

        File.join(File.realpath(dir), File.basename(expanded))
      rescue SystemCallError
        expanded
      end

      def relative_to_root(candidate)
        if candidate == root || candidate == expanded_root
          '.'
        elsif PathUtil.descendant_of?(candidate, root)
          PathUtil.relative_path(candidate, root)
        elsif expanded_root != root && PathUtil.descendant_of?(candidate, expanded_root)
          PathUtil.relative_path(candidate, expanded_root)
        end
      end
    end
  end
end
