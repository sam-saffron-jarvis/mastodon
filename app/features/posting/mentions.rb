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
end
