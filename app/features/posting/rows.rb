# frozen_string_literal: true

# Encode the post row independently of association state and commit effects.
module Posting::Rows
  def self.insert(db, status)
    Reblogs::Persistence.require_kept_target!(db, status.reblog_of_id) if status.reblog?
    binds = attributes(status)
    if !status.override_timestamps && status.created_at < Time.now.utc && status.created_at != status.updated_at
      insert_backdated(db, status, binds)
    elsif status.id
      Posting::Queries::InsertStatusWithId.call(db, id: status.id, **binds)
    else
      Posting::Queries::InsertStatus.call(db, **binds)
    end
  end

  def self.update(db, status, columns)
    binds = attributes(status).except(:created_at)
    raise ArgumentError, 'Unsupported status columns' unless (columns - binds.keys).empty?

    Posting::Queries::UpdateStatus.call(db, id: status.id, columns: columns.map(&:to_s), **binds)
  end

  def self.insert_backdated(db, status, binds)
    query = Posting::Queries::InsertStatusWithId.variant(:ignore_id_collision)
    101.times do
      status.id = Mastodon::Snowflake.id_at(status.created_at)
      row = query.call(db, id: status.id, **binds)
      return row if row
    end

    # Only the explicitly handled Snowflake primary-key collision can reach
    # here. Propagate the actual error if the bounded allocation exhausted.
    status.id = Mastodon::Snowflake.id_at(status.created_at)
    Posting::Queries::InsertStatusWithId.call(db, id: status.id, **binds)
  end
  private_class_method :insert_backdated

  def self.attributes(status)
    {
      account_id: status.account_id, application_id: status.application_id, conversation_id: status.conversation_id,
      created_at: cast_time(status.created_at), deleted_at: cast_time(status.deleted_at),
      edited_at: cast_time(status.edited_at), fetched_replies_at: cast_time(status.fetched_replies_at),
      language: status.language, local: status[:local], ordered_media_attachment_ids: status.ordered_media_attachment_ids,
      poll_id: status.poll_id, quote_approval_policy: status.quote_approval_policy || 0,
      reblog_of_id: status.reblog_of_id, reply: status.reply? || false, sensitive: status.sensitive?,
      spoiler_text: status.spoiler_text.to_s, text: status.text.to_s, trendable: status[:trendable],
      updated_at: cast_time(status.updated_at || Time.now.utc), uri: status.uri, url: status.url,
      visibility: status.visibility_value || 0, in_reply_to_account_id: status.in_reply_to_account_id,
      in_reply_to_id: status.in_reply_to_id,
    }
  end
  private_class_method :attributes

  def self.cast_time(value)
    return nil if value.nil?
    return value.getutc.floor(6) if value.is_a?(Time)
    return value.to_time.getutc.floor(6) if value.respond_to?(:to_time)

    value
  end
  private_class_method :cast_time
end
