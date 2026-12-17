# frozen_string_literal: true

module Posting::Mentions
  def self.for_status(status)
    return [] unless status.persisted?

    Mention.for_status(status.id).each { |mention| mention.preload_status(status) }
  end

  # Even a no-op scan fires update effects after commit, without rewriting
  # the live status or bumping its timestamp.
  def self.commit_scan!(status, db: nil, transaction: nil)
    return Posting::Revision.commit_in!(db, transaction, status) if status.changed? && db
    return Posting::Revision.commit!(status) if status.changed?

    transaction ||= ApplicationRecord.current_transaction
    transaction.after_commit { Posting::Updated.call(status) }
  end

  def self.persist_assigned(status, mentions, db: nil)
    mentions.each do |mention|
      next unless mention.new_record?

      mention.status = status
      if db
        mention.save!(db:)
      else
        mention.save!
      end
    end
  end

  def self.reconcile_scan(status, previous:, current:)
    current = reject_blocked(status.account_id, current)
    unless status.persisted?
      status.preload_mentions(current.uniq)
      status.preload_active_mentions(status.mentions.reject(&:silent?))
      return
    end

    current.each do |mention|
      mention.status_id = status.id
      mention.save! if mention.new_record? || mention.silent == false
    end
    silence(status.id, previous - current)
    status.reset_mentions
  end

  # A later delivery can extend the audience of an existing remote post.
  # Decide access and visibility from the same locked version of that post.
  def self.deliver_to_inbox(status, recipient)
    Status.write do |db, transaction|
      next false unless status.lock_for_edit(db)
      next true if Queries::ForRecipient.call(db, status_id: status.id, account_id: recipient.id)

      Mention.new(status:, account: recipient, silent: true).save!
      if status.direct_visibility?
        status.visibility = :limited
        raise Mastodon::Persistence::RecordInvalid, status unless status.valid?

        status.accept_revision!(Posting::Queries::ExpandAudience.call(db, id: status.id, author: status.account_id, now: Time.now.utc.floor(6)))
        transaction.after_commit { Posting::Updated.call(status) }
      end

      if recipient.following?(status.account)
        transaction.after_commit { FeedInsertWorker.perform_async(status.id, recipient.id, 'home') }
      end
      true
    end
  end

  def self.replace_from_federation(status, account_ids)
    existing = status.mentions
    by_account_id = existing.index_by(&:account_id)
    updated = existing.dup

    account_ids.uniq.each do |account_id|
      if (mention = by_account_id[account_id])
        activate(mention) if mention.silent?
      else
        updated << Mention.new(status:, account_id:).tap(&:save!)
      end
    end

    # Existing recipients retain access even when no longer in the text.
    existing.each do |mention|
      next if account_ids.include?(mention.account_id) || mention.silent?

      mention.silent = true
      mention.save!
    end

    status.preload_mentions(updated)
    status.preload_active_mentions(updated.reject(&:silent?))
  end

  def self.resolve_recipient(status, account_id)
    row = Status.read { |db| Posting::Mentions::Queries::ForRecipient.call(db, status_id: status.id, account_id:) }
    if row
      mention = Mention.instantiate(row.to_h).preload_status(status)
      activate(mention) if mention.silent?
    else
      Mention.new(status:, account_id:).tap(&:save!)
    end
  end

  def self.activate(mention)
    mention.silent = false
    mention.save!
  end
  private_class_method :activate

  def self.reject_blocked(author_id, mentions)
    return mentions if mentions.empty?

    domains = mentions.filter_map { |mention| mention.account.domain }.uniq
    blocked_domains = Set.new(domains.empty? ? [] : AccountDomainBlock.blocked_domains(author_id, domains))
    blocked_accounts = Set.new(Block.blocked_ids(author_id, mentions.map(&:account_id)))
    dropped, allowed = mentions.partition do |mention|
      blocked_accounts.include?(mention.account_id) || blocked_domains.include?(mention.account.domain)
    end
    dropped.each { |mention| mention.persisted? ? mention.destroy : mention.mark_destroyed }
    allowed
  end
  private_class_method :reject_blocked

  def self.silence(status_id, mentions)
    scanned = mentions.select(&:persisted?)
    return if scanned.empty?

    Status.write do |db|
      Queries::Silence.call(db, status_id:, ids: scanned.map(&:id), account_ids: scanned.map(&:account_id), updated_at: Time.now.utc.floor(6))
    end
  end
  private_class_method :silence
end
