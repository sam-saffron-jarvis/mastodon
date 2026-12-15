# frozen_string_literal: true

class AfterBlockDomainFromAccountService < BaseService
  include Payloadable

  BATCH_SIZE = 1_000

  # This service does not create an AccountDomainBlock record,
  # it's meant to be called after such a record has been created
  # synchronously, to "clean up"
  def call(account, domain)
    @account = account
    @domain  = domain
    @domain_block_event = nil

    clear_notifications_and_permissions!
    remove_follows!
    reject_existing_followers!
    reject_pending_follow_requests!
    notify_of_severed_relationships!
  end

  private

  def remove_follows!
    each_domain_page(UserDomainSeveranceQueries::OutgoingFollows, account_id: @account.id) do |rows|
      follows = rows.map do |row|
        Follow.instantiate(row.follow_attributes).tap do |follow|
          follow.account = @account
          follow.target_account = Account.instantiate(row.peer_attributes)
        end
      end
      domain_block_event.import_from_active_follows!(follows)
      follows.each { |follow| UnfollowService.new.call(@account, follow.target_account) }
    end
  end

  def clear_notifications_and_permissions!
    each_domain_page(UserDomainSeveranceQueries::SenderAccounts) do |rows|
      from_account_ids = rows.map(&:id)
      Account.write do |db|
        NotificationQueries::DeleteWhere.variant(:account_id, :from_account_ids).call(db, account_id: @account.id, from_account_ids:)
        NotificationPermissionQueries::Delete.variant(:account, :from_accounts).call(db, account_id: @account.id, from_account_ids:)
      end
    end
  end

  def reject_existing_followers!
    each_domain_page(UserDomainSeveranceQueries::IncomingFollows, account_id: @account.id) do |rows|
      follows = rows.map do |row|
        Follow.instantiate(row.follow_attributes).tap do |follow|
          follow.account = Account.instantiate(row.peer_attributes)
          follow.target_account = @account
        end
      end
      domain_block_event.import_from_passive_follows!(follows)
      follows.each { |follow| reject_follow!(follow) }
    end
  end

  def each_domain_page(query, **binds)
    args = binds.merge(domain: @domain, limit: BATCH_SIZE)
    loop do
      statement = args.key?(:after_id) ? query.variant(:after) : query
      rows = Account.read { |db| statement.call(db, **args) }
      break if rows.empty?

      yield rows
      break if rows.size < BATCH_SIZE

      args[:after_id] = rows.last.id
    end
  end

  def reject_pending_follow_requests!
    FollowRequests.each_for_domain(@account.id, @domain) do |follow_request|
      FollowRequests.destroy!(follow_request)
      deliver_reject(follow_request)
    end
  end

  def reject_follow!(follow)
    follow.destroy
    deliver_reject(follow)
  end

  def deliver_reject(follow)
    return unless follow.account.activitypub?

    ActivityPub::DeliveryWorker.perform_async(serialize_payload(follow, ActivityPub::RejectFollowSerializer).to_json, @account.id, follow.account.inbox_url)
  end

  def notify_of_severed_relationships!
    return if @domain_block_event.nil?

    event = AccountRelationshipSeveranceEvent.record_for_account!(account_id: @account.id, relationship_severance_event_id: @domain_block_event.id)
    LocalNotificationWorker.perform_async(@account.id, event.id, 'AccountRelationshipSeveranceEvent', 'severed_relationships')
  end

  def domain_block_event
    @domain_block_event ||= RelationshipSeveranceEvent.record_domain_block!(@domain, initiated_by_account: true)
  end
end
