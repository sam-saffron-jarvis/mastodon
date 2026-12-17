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
      created_at: status.created_at&.floor(6), deleted_at: status.deleted_at&.floor(6),
      edited_at: status.edited_at&.floor(6), fetched_replies_at: status.fetched_replies_at&.floor(6),
      language: status.language, local: status[:local], ordered_media_attachment_ids: status.ordered_media_attachment_ids,
      poll_id: status.poll_id, quote_approval_policy: status.quote_approval_policy,
      reblog_of_id: status.reblog_of_id, reply: status.reply?, sensitive: status.sensitive?,
      spoiler_text: status.spoiler_text, text: status.text, trendable: status[:trendable],
      updated_at: status.updated_at&.floor(6), uri: status.uri, url: status.url,
      visibility: status.visibility_value || 0, in_reply_to_account_id: status.in_reply_to_account_id,
      in_reply_to_id: status.in_reply_to_id,
    }
  end
  private_class_method :attributes
end
