# frozen_string_literal: true

class EmojiPurgeTargets
  def self.all(remote_only: false)
    new(remote_only ? [:remote] : [])
  end

  def self.outside_allowlist
    new(%i(remote outside_allowlist))
  end

  def self.domains(domains, subdomain_patterns)
    new(%i(remote domains), domains: domains, subdomain_patterns: subdomain_patterns)
  end

  def self.uris(uri_patterns)
    new(%i(remote uris), uri_patterns: uri_patterns)
  end

  def initialize(parts, **binds)
    @parts = parts
    @binds = binds
  end

  def count
    query = @parts.empty? ? EmojiMaintenanceQueries::PurgeCount : EmojiMaintenanceQueries::PurgeCount.variant(*@parts)
    CustomEmoji.read { |db| query.call(db, **@binds) }
  end

  def find_each(batch_size: 1000)
    return enum_for(:find_each, batch_size: batch_size) unless block_given?

    query = @parts.empty? ? EmojiMaintenanceQueries::PurgeBatch : EmojiMaintenanceQueries::PurgeBatch.variant(*@parts)
    after_id = 0
    loop do
      rows = CustomEmoji.read { |db| query.call(db, **@binds, limit: batch_size, after_id: after_id) }
      break if rows.empty?

      after_id = rows.last.id
      rows.each { |row| yield CustomEmoji.instantiate(row.to_h) }
      break if rows.size < batch_size
    end
  end
end
