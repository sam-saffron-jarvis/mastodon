# frozen_string_literal: true

module Posting::Tags
  def self.reconcile_scan(status, remote_names)
    account = status.account
    names = status.local? ? Extractor.extract_hashtags(status.text) : remote_names
    previous = status.tags.to_a
    reconcile(status, account, previous:, current: Tag.find_or_create_by_names(names))
  end

  def self.reconcile_remote_edit(status, account, names)
    previous = status.tags.to_a
    current = names.filter_map do |name|
      tag = Tag.find_or_create_by({ name: Tag.normalize_value_for(:name, name), display_name: name })
      tag if tag.persisted?
    rescue Mastodon::Persistence::RecordInvalid
      nil
    end.uniq
    reconcile(status, account, previous:, current:)
  end

  def self.reconcile(status, account, previous:, current:)
    status.preload_tags(current)
    replace(status.id, previous:, current:) if status.persisted?
    return unless status.distributable?

    added = current - previous
    FeaturedTags.increment_for(account, added.map(&:id), status.created_at) unless added.empty?

    removed = previous - current
    return if removed.empty?

    FeaturedTags.for_tag_ids(account, removed.map(&:id)).each { |tag| FeaturedTags.decrement(tag, status) }
  end
  private_class_method :reconcile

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
    return if removed.empty? && added.empty?

    Status.write do |db|
      removed.each { |tag_id| StatusGraphQueries::RemoveStatusTag.call(db, status_id:, tag_id:) }
      added.each { |tag_id| StatusGraphQueries::AddStatusTag.call(db, status_id:, tag_id:) }
    end
  end
end
