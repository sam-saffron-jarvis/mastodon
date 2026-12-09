# frozen_string_literal: true

module PollVoteRepository
  def self.run(query, source: Qsql.source, **params)
    source.with(connection_owner: ApplicationRecord) { |db| query.call(db, **params) }
  end

  def self.voted?(poll_id, account_id, source: nil)
    poll_id.present? && account_id.present? && run(PollVoteQueries::Voted, poll_id:, account_id:, source: source || Qsql.source).present?
  end

  def self.choices(poll_id, account_id, source: nil)
    return [] unless poll_id && account_id

    run(PollVoteQueries::Choices, poll_id:, account_id:, source: source || Qsql.source)
  end

  def self.each_local_voter_batch(poll_id, &block)
    each_batch(PollVoteQueries::LocalVoterBatch, 1000, poll_id:, &block)
  end

  def self.each_local_voted_status_batch(limit:, &block)
    sql_limit = limit.is_a?(Float) ? limit.to_i : limit
    each_batch(PollVoteQueries::LocalVotedStatusBatch, limit, limit: sql_limit, &block)
  end

  def self.reassign_account(from_id, account_id)
    return if from_id == account_id

    each_batch(PollVoteQueries::AccountBatch, 1000, account_id: from_id) do |ids|
      ids.each { |id| run(PollVoteQueries::Reassign, id:, account_id:, now: timestamp) }
    end
  end

  # Match Rails' PostgreSQL timestamp serialization (truncate, not round).
  def self.timestamp
    Time.now.utc.floor(6)
  end

  def self.each_batch(query, size, **params)
    loop do
      batch = run(query, **params)
      break if batch.empty?

      yield batch
      break if batch.size < size

      after_id = batch.last.respond_to?(:id) ? batch.last.id : batch.last
      query = query.variant(:after) unless params.key?(:after_id)
      params[:after_id] = after_id
    end
  end
  private_class_method :each_batch
end
