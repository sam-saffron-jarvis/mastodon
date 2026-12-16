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

  def self.persist_assigned(status, mentions)
    mentions.each do |mention|
      next if mention.persisted? && mention.status_id == status.id && !mention.changes.key?('status_id')

      mention.status = status
      mention.save!
    end
  end
end
