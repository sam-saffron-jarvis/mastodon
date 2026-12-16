# frozen_string_literal: true

class ReportService < BaseService
  include Payloadable

  def call(source_account, target_account, options = {})
    @source_account = source_account
    @target_account = target_account
    @status_ids     = options.delete(:status_ids).presence || []
    @collection_ids = options.delete(:collection_ids).presence || []
    @comment        = options.delete(:comment).presence || ''
    @category       = options[:rule_ids].present? ? 'violation' : (options.delete(:category).presence || 'other')
    @rule_ids       = options.delete(:rule_ids).presence
    @application    = options.delete(:application).presence
    @options        = options

    raise Mastodon::Persistence::RecordNotFound if @target_account.unavailable?

    create_report!
    notify_staff!

    if forward?
      forward_to_origin!
      forward_to_replied_to!
    end

    @report
  end

  private

  def create_report!
    @report = Report.create!(
      account: @source_account,
      target_account: @target_account,
      status_ids: reported_status_ids,
      collection_ids: reported_collection_ids,
      comment: @comment,
      uri: @options[:uri],
      forwarded: forward_to_origin?,
      category: @category,
      rule_ids: @rule_ids,
      application: @application
    )
  end

  def notify_staff!
    return if @report.unresolved_siblings?

    StaffNotifications.each_recipient(:manage_reports) do |u|
      LocalNotificationWorker.perform_async(u.account_id, @report.id, 'Report', 'admin.report')
      AdminMailer.with(recipient: u.account).new_report(@report).deliver_later if u.settings['notification_emails.report']
    end
  end

  def forward_to_origin!
    return unless forward_to_origin?

    # Send report to the server where the account originates from
    ActivityPub::DeliveryWorker.perform_async(payload, some_local_account.id, @target_account.inbox_url)
  end

  def forward_to_replied_to!
    # Send report to servers to which the account was replying to, so they also have a chance to act
    urls = Report.read do |db|
      ReportQueries::ReplyInboxes.call(db, ids: @report.status_ids, domains: forward_to_domains)
    end
    inbox_urls = DeliveryFailureTracker.without_unavailable(urls.compact) - [@target_account.inbox_url, @target_account.shared_inbox_url]

    inbox_urls.each do |inbox_url|
      ActivityPub::DeliveryWorker.perform_async(payload, some_local_account.id, inbox_url)
    end
  end

  def forward?
    !@target_account.local? && ActiveModel::Type::Boolean.new.cast(@options[:forward])
  end

  def forward_to_origin?
    forward? && forward_to_domains.include?(@target_account.domain)
  end

  def forward_to_domains
    @forward_to_domains ||= (@options[:forward_to_domains] || [@target_account.domain]).filter_map { |domain| TagManager.instance.normalize_domain(domain) }.uniq
  end

  def reported_status_ids
    return AccountStatusesFilter.new(@target_account, @source_account).reportable_status_ids(Array(@status_ids), require_all: true) if @source_account.local?

    # Deleted posts are eligible; a missing post must not invalidate a report.
    Report.read do |db|
      ReportQueries::RemoteStatusIds.call(db, target_id: @target_account.id, domain: @source_account.domain, ids: Array(@status_ids).map(&:to_i))
    end
  end

  def reported_collection_ids
    Report.owned_collection_ids(@target_account.id, Array(@collection_ids), require_all: true)
  end

  def payload
    serialize_payload(@report, ActivityPub::FlagSerializer, account: some_local_account).to_json
  end

  def some_local_account
    @some_local_account ||= Account.representative
  end
end
