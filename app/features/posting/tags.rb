# frozen_string_literal: true

module Posting::Tags
  def self.add(status_id, tag)
    Status.write { |db| link(db, status_id, tag) }
  end

  def self.link(db, status_id, tag)
    tag.save! if tag.new_record?
    StatusGraphQueries::AddStatusTag.call(db, status_id:, tag_id: tag.id)
  end

  def self.replace(status_id, previous:, current:)
    old_ids = previous.map(&:id).compact
    new_ids = current.map(&:id).compact
    removed = old_ids - new_ids
    added = new_ids - old_ids
    Status.write do |db|
      removed.each { |tag_id| StatusGraphQueries::RemoveStatusTag.call(db, status_id:, tag_id:) }
      added.each { |tag_id| StatusGraphQueries::AddStatusTag.call(db, status_id:, tag_id:) }
    end
  end
end
