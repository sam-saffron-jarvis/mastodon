# frozen_string_literal: true

module NativeTimeline
  # Opt-in, per-process cache for formatted HTML only. The caller must still
  # determine whether the status/profile is visible and render all metadata.
  class ContentCache
    MAX_ENTRIES = 4_096
    MAX_ENTRY_BYTES = 8 * 1024 # Source text plus rendered HTML; at most 32 MiB of string data.
    LOCAL_DEPENDENCY_SIGNS = /[@＠#＃]/
    PROFILE_KINDS = %i(note field verified_field).freeze
    PROFILE_OPTIONS = %i(multiline with_domains with_rel_me).freeze

    def initialize(max_entries: MAX_ENTRIES)
      raise ArgumentError, 'max_entries must be a positive integer' unless max_entries.is_a?(Integer) && max_entries.positive?

      @max_entries = max_entries
      @entries = {}
      @lock = Mutex.new
    end

    # Pass quoted: true for any local quote, even if its target is not loaded.
    # The quote fallback can change independently of the quoting status's row.
    def fetch_status(id:, updated_at:, edited_at:, text:, local:, quoted:, &)
      return yield if local && quoted
      return yield unless cacheable_input?(id, updated_at, text, local)
      return yield unless edited_at.nil? || edited_at.instance_of?(Time)

      fetch([:status, id, updated_at, edited_at, local, text.encoding, text], &)
    end

    # For :verified_field use the raw field value, not the extracted URL, so
    # URL extraction can also run only on misses. Keep names and verification
    # timestamps outside the block; the result must be just the HTML string.
    def fetch_profile(id:, updated_at:, text:, local:, kind:, **options, &)
      return yield unless PROFILE_KINDS.include?(kind) && cacheable_input?(id, updated_at, text, local)
      return yield unless options.all? { |key, value| PROFILE_OPTIONS.include?(key) && (value.nil? || value == true || value == false) }

      fetch([:profile, kind, id, updated_at, local, options.freeze, text.encoding, text], &)
    end

    private

    def cacheable_input?(id, updated_at, text, local)
      return false unless id.is_a?(Integer) && updated_at.instance_of?(Time)
      return false unless text.instance_of?(String) && !text.empty? && text.bytesize <= MAX_ENTRY_BYTES
      return false unless text.ascii_only? || (text.encoding == Encoding::UTF_8 && text.valid_encoding?)

      # Mentions can depend on the author, active mentions and resolved
      # accounts. Hashtag links depend on routing defaults. Conservatively
      # bypass even false positives rather than looking up their dependencies.
      !local || !LOCAL_DEPENDENCY_SIGNS.match?(text)
    end

    def fetch(key)
      cached = @lock.synchronize { @entries[key] }
      return cached.dup if cached

      key[-1] = key.last.dup.freeze unless key.last.frozen?
      key.freeze

      # Do not serialize formatting across threads. Concurrent misses for the
      # same key may duplicate work, but only one result is retained.
      html = yield
      if html.is_a?(String) && key.last.bytesize + html.bytesize <= MAX_ENTRY_BYTES
        stored = html.dup.freeze
        @lock.synchronize do
          unless @entries.key?(key)
            @entries.shift if @entries.size >= @max_entries # FIFO, with read-only hits.
            @entries[key] = stored
          end
        end
      end
      html
    end

    DEFAULT = new
  end
end
