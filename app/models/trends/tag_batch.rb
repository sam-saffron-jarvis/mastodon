# frozen_string_literal: true

class Trends::TagBatch
  include ActiveModel::Model
  include Authorization

  attr_accessor :tag_ids, :action, :current_account

  def save
    case action
    when 'approve'
      approve!
    when 'reject'
      reject!
    end
  end

  private

  def tags
    @tags ||= Tag.where(id: tag_ids)
  end

  def approve!
    tags.each { |tag| authorize(tag, :review?) }
    review!(true)
  end

  def reject!
    tags.each { |tag| authorize(tag, :review?) }
    review!(false)
  end

  def review!(trendable)
    ids = tags.map(&:id)
    return if ids.empty?

    Tag.write do |db, transaction|
      RankedTrendQueries::ReviewTags.call(db, ids: ids, trendable: trendable, reviewed_at: action_time.floor(6))
      transaction.after_commit { TagIndexSync.enqueue(ids) } if Chewy.enabled?
    end
  end

  def action_time
    @action_time ||= Time.now.utc
  end
end
