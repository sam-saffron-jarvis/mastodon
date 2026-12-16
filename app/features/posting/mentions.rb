# frozen_string_literal: true

module Posting::Mentions
  def self.for_status(status)
    return [] unless status.persisted?

    Mention.for_status(status.id).each { |mention| mention.preload_status(status) }
  end

  def self.replace(status, mentions)
    Status.write do
      (for_status(status) - mentions).each(&:destroy)
      persist_assigned(status, mentions)
    end
  end

  # Even a no-op scan fires update effects after commit, without rewriting
  # the live status or bumping its timestamp.
  def self.commit_scan!(status)
    return status.save! if status.changed?

    Status.write { |_, transaction| transaction.after_commit { Posting::Updated.call(status) } }
  end

  def self.persist_assigned(status, mentions)
    mentions.each do |mention|
      next if mention.persisted? && mention.status_id == status.id && !mention.changes.key?('status_id')

      mention.status = status
      mention.save!
    end
  end

  def self.reconcile_scan(status, previous:, current:)
    current = reject_blocked(status.account_id, current)
    unless status.persisted?
      status.mentions = current.uniq
      return
    end

    current.each do |mention|
      mention.status_id = status.id
      mention.save! if mention.new_record? || mention.silent == false
    end
    silence(previous - current)
    status.reset_mentions
  end

  def self.replace_from_federation(status, account_ids)
    existing = status.mentions
    by_account_id = existing.index_by(&:account_id)
    updated = existing.dup

    account_ids.uniq.each do |account_id|
      if (mention = by_account_id[account_id])
        activate(mention) if mention.silent?
      else
        updated << Mention.create!(status_id: status.id, account_id:, silent: false)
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
      Mention.create!(status_id: status.id, account_id:, silent: false)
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

  def self.silence(mentions)
    ids = mentions.filter_map(&:id)
    return if ids.empty?

    Status.write { |db| Posting::Mentions::Queries::Silence.call(db, ids:, updated_at: Time.now.utc.floor(6)) }
  end
  private_class_method :silence
end
