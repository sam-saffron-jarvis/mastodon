# frozen_string_literal: true

module TrendReview
  # A moderator's eligibility override keeps ordinary status validation and
  # save effects instead of editing the post or bypassing the status writer.
  def self.set_status_trendable(status, trendable)
    Status.write do |db, transaction|
      status.lock_for_edit!(db)
      status.trendable = trendable
      next false unless status.valid?

      row = RankedTrendQueries::ReviewPost.call(db, id: status.id, trendable:, now: Time.now.utc.floor(6))
      status.accept_revision!(row)
      transaction.after_commit { Posting::Updated.call(status) }
      true
    end
  end

  def self.for_email(links, tags, statuses)
    link_rows, tag_rows, status_rows = Qsql.with do |db|
      handles = db.pipeline do |pipeline|
        [
          pipeline.call(Queries::Links, ids: links.map(&:id)),
          pipeline.call(Queries::Tags, ids: tags.map(&:id)),
          pipeline.call(Queries::Statuses, ids: statuses.map(&:id)),
        ]
      end
      handles.map(&:value)
    end

    [
      attach_existing_trends(links, link_rows, PreviewCardTrend),
      attach_existing_trends(tags, tag_rows, TagTrend),
      attach_existing_trends(statuses, status_rows, StatusTrend),
    ]
  end

  def self.attach_existing_trends(records, rows, model)
    records.filter_map do |record|
      row = rows[record.id]
      record.preload_trend(model.instantiate(row.to_h)) if row
    end
  end
  private_class_method :attach_existing_trends
end
