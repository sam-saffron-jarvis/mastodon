# frozen_string_literal: true

class NativeAccountRelationshipsPresenter < AccountRelationshipsPresenter
  private

  def cold_map(kind)
    cold_relationships.fetch(kind)
  end

  def cold_domain_blocks(domains)
    return [] if domains.empty?

    Qsql.with { |db| NativePolledReadQueries::DomainBlocks.call(db, viewer_id: @current_account_id, domains:) }
  end

  def cold_relationships
    @cold_relationships ||= %i(following followed_by blocking blocked_by muting requested requested_by endorsed account_note).index_with { {} }.tap do |results|
      next if @uncached_account_ids.empty?

      rows = Qsql.with { |db| NativePolledReadQueries::Relationships.call(db, viewer_id: @current_account_id, ids: @uncached_account_ids) }
      rows.each do |row|
        %i(followed_by blocking blocked_by requested_by endorsed).each { |kind| results[kind][row.id] = true if row.public_send(kind) }
        results[:following][row.id] = { reblogs: row.show_reblogs, notify: row.notify, languages: row.languages } if row.following
        results[:muting][row.id] = { notifications: row.hide_notifications, expires_at: row.expires_at&.in_time_zone } if row.muting
        results[:requested][row.id] = { reblogs: row.requested_reblogs, notify: row.requested_notify, languages: row.requested_languages } if row.requested
        results[:account_note][row.id] = { comment: row.comment } if row.comment
      end
    end
  end
end
