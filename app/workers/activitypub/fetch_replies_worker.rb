# frozen_string_literal: true

class ActivityPub::FetchRepliesWorker
  include Sidekiq::Worker
  include ExponentialBackoff

  sidekiq_options queue: 'pull', retry: 3

  PARENT_ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  private_constant :PARENT_ID_TYPE

  def perform(parent_status_id, replies_uri, options = {})
    id = cast_parent_id(parent_status_id)
    return true if id.nil?

    author = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      ActivityPubFetchRepliesQueries::ParentAuthor.call(db, id:)
    end
    return true if author.nil?

    ActivityPub::FetchRepliesService.new.call(author.uri, replies_uri, **options.deep_symbolize_keys)
  rescue Mastodon::Persistence::RecordNotFound
    true
  end

  private

  def cast_parent_id(id)
    PARENT_ID_TYPE.serialize(id)
  rescue ActiveModel::RangeError
    nil
  end
end
