# frozen_string_literal: true

module Relationships::Reads
  BOOLEAN_KINDS = %i(followed_by blocking blocked_by requested_by endorsed).freeze
  KINDS = (BOOLEAN_KINDS + %i(following muting requested account_note)).freeze

  module_function

  def accounts(ids, with_suspended:)
    query = with_suspended ? Queries::RelationshipTargets : Queries::RelationshipTargets.variant(:without_suspended)
    Account.read { |db| query.call(db, ids:) }
  end

  def between_accounts(viewer_id, ids, domains)
    rows, blocked_domains = read_with_domains(Queries::BetweenAccounts, viewer_id, ids, domains)
    maps = KINDS.index_with { {} }
    rows.each do |row|
      BOOLEAN_KINDS.each { |kind| maps[kind][row.id] = true if row.public_send(kind) }
      maps[:following][row.id] = follow_preferences(row) if row.following
      maps[:muting][row.id] = mute_preferences(row) if row.muting
      maps[:requested][row.id] = { reblogs: row.requested_reblogs, notify: row.requested_notify, languages: row.requested_languages } if row.requested
      maps[:account_note][row.id] = { comment: row.comment } if row.noted
    end
    [maps, blocked_domains]
  end

  # Rendering needs membership, not the follow and mute preferences. Restrict
  # negative incoming-block answers to this snapshot's authors: a nested
  # quote can name somebody we have not checked.
  def post_authors(db, viewer_id, author_ids, domains)
    maps = %i(following blocked_by blocking muting domain_blocking_by_domain).index_with { {} }
    maps[:blocked_by_scope] = author_ids.to_set
    return maps if author_ids.empty?

    NativeTimelineRelationshipQueries::QuoteAuthorFlags.call(db, viewer_id:, author_ids:, domains:).each do |kind, id, domain|
      maps.fetch(kind.to_sym)[id || domain] = true
    end
    maps
  end

  def policies(viewer_id, ids, domains, skip_blocking_and_muting: false, scoped: false)
    ids = account_ids(ids)
    domains = skip_blocking_and_muting ? [] : Array(domains).compact.map(&:to_s).uniq
    query = skip_blocking_and_muting ? Queries::FollowAndIncomingBlockPolicies : Queries::Policies
    rows, blocked_domains = read_with_domains(query, viewer_id, ids, domains)
    maps = { blocked_by: {}, following: {} }
    maps[:blocked_by_scope] = ids.to_set if scoped
    maps.merge!(blocking: {}, muting: {}, domain_blocking_by_domain: blocked_domains.index_with(true)) unless skip_blocking_and_muting
    rows.each do |row|
      maps[:blocked_by][row.id] = true if row.blocked_by
      maps[:following][row.id] = follow_preferences(row) if row.following
      next if skip_blocking_and_muting

      maps[:blocking][row.id] = true if row.blocking
      maps[:muting][row.id] = mute_preferences(row) if row.muting
    end
    maps
  end

  def follows_any?(viewer_id)
    !!viewer_id && Account.read { |db| Queries::FollowsAny.call(db, viewer_id:) }
  end

  def following?(viewer_id, targets, without_reblogs: false)
    query = without_reblogs ? Queries::Following.variant(:without_reblogs) : Queries::Following
    edge?(query, viewer_id, targets)
  end

  def blocking?(viewer_id, targets)
    edge?(Queries::Blocking, viewer_id, targets)
  end

  def blocked_by?(viewer_id, targets)
    edge?(Queries::BlockedBy, viewer_id, targets)
  end

  def edge?(query, viewer_id, targets)
    ids = account_ids(targets)
    return false if viewer_id.nil? || ids.empty?

    Account.read { |db| query.call(db, viewer_id:, ids:) }
  end
  private_class_method :edge?

  def account_ids(targets)
    Array(targets).filter_map { |target| Account.cast_id(target.is_a?(Account) ? target.id : target) }.uniq
  end
  private_class_method :account_ids

  def read_with_domains(query, viewer_id, ids, domains)
    return [[], []] if viewer_id.nil? || (ids.empty? && domains.empty?)

    rows, blocks = Account.read do |db|
      db.pipeline do |batch|
        rows = batch.call(query, viewer_id:, ids:) unless ids.empty?
        blocks = batch.call(Queries::BlockedDomains, viewer_id:, domains:) unless domains.empty?
        [rows, blocks]
      end
    end
    [rows&.value || [], blocks&.value || []]
  end
  private_class_method :read_with_domains

  def follow_preferences(row)
    { reblogs: !!row.show_reblogs, notify: !!row.notify, languages: row.languages }
  end
  private_class_method :follow_preferences

  def mute_preferences(row)
    { notifications: row.hide_notifications, expires_at: row.expires_at&.in_time_zone }
  end
  private_class_method :mute_preferences
end
