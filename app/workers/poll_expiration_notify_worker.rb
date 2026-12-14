# frozen_string_literal: true

class PollExpirationNotifyWorker
  include Sidekiq::Worker

  sidekiq_options lock: :until_executing

  def perform(poll_id)
    @poll = Poll.find(poll_id)

    return if missing_expiration?

    requeue! && return if not_due_yet?

    notify_remote_voters_and_owner! if @poll.local?
    notify_local_voters!
  rescue Mastodon::Persistence::RecordNotFound
    true
  end

  def self.remove_from_scheduled(poll_id)
    queue = Sidekiq::ScheduledSet.new
    queue.select { |scheduled| scheduled.klass == name && scheduled.args[0] == poll_id }.map(&:delete)
  end

  private

  def missing_expiration?
    @poll.expires_at.nil?
  end

  def not_due_yet?
    @poll.expires_at.present? && !@poll.expired?
  end

  def requeue!
    PollExpirationNotifyWorker.perform_at(@poll.expires_at + 5.minutes, @poll.id)
  end

  def notify_remote_voters_and_owner!
    ActivityPub::DistributePollUpdateWorker.perform_async(expiration_owner_id)
    LocalNotificationWorker.perform_async(@poll.account_id, @poll.id, 'Poll', 'poll')
  end

  def expiration_owner_id
    # Only for the fresh Poll from #perform, before its status association is read.
    # Use the association's kept scope without loading a Status for one ID.
    query = @poll.association(:status).scope.reselect(:id)
    id = Status.with_connection { |connection| connection.select_value(query.arel, 'Poll expiration owner') }
    return Status.type_for_attribute('id').deserialize(id) unless id.nil?

    # Preserve the required owner's `status.id` failure before enqueue.
    raise NoMethodError.new("undefined method 'id' for nil", :id, [], receiver: nil)
  end

  def notify_local_voters!
    PollVoteRepository.each_local_voter_batch(@poll.id) do |account_ids|
      LocalNotificationWorker.push_bulk(account_ids) do |id|
        [id, @poll.id, 'Poll', 'poll']
      end
    end
  end
end
