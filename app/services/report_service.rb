# frozen_string_literal: true

class ReportService < BaseService
  include Payloadable

  def call(source_account, target_account, options = {})
    raise Mastodon::Persistence::RecordNotFound if target_account.unavailable?

    status_ids = reported_status_ids(source_account, target_account, Array(options[:status_ids].presence))
    collection_ids = Report.owned_collection_ids(target_account.id, Array(options[:collection_ids].presence), require_all: true)
    domains = forwarding_domains(target_account, options)
    rule_ids = options[:rule_ids].presence

    report = Report.create!(
      account: source_account,
      target_account:,
      status_ids:,
      collection_ids:,
      comment: options[:comment].presence || '',
      uri: options[:uri],
      forwarded: domains&.include?(target_account.domain) || false,
      category: rule_ids ? 'violation' : (options[:category].presence || 'other'),
      rule_ids:,
      application: options[:application].presence
    )
    notify_staff!(report)
    forward!(report, target_account, domains) if domains
    report
  end

  private

  def notify_staff!(report)
    return if report.unresolved_siblings?

    StaffNotifications.each_recipient(:manage_reports) do |user|
      LocalNotificationWorker.perform_async(user.account_id, report.id, 'Report', 'admin.report')
      AdminMailer.with(recipient: user.account).new_report(report).deliver_later if user.settings['notification_emails.report']
    end
  end

  def forward!(report, target_account, domains)
    # Load and serialize only if there's a destination. All destinations get
    # the same evidence, even if a report is edited between enqueues.
    sender = payload = nil
    deliver = lambda do |inbox_url|
      sender ||= Account.representative
      payload ||= serialize_payload(report, ActivityPub::FlagSerializer, account: sender).to_json
      ActivityPub::DeliveryWorker.perform_async(payload, sender.id, inbox_url)
    end

    deliver.call(target_account.inbox_url) if report.forwarded?

    urls = Report.read do |db|
      ReportQueries::ReplyInboxes.call(db, ids: report.status_ids, domains:)
    end
    inbox_urls = DeliveryFailureTracker.without_unavailable(urls.compact) - [target_account.inbox_url, target_account.shared_inbox_url]
    inbox_urls.each(&deliver)
  end

  def forwarding_domains(target_account, options)
    return if target_account.local? || !ActiveModel::Type::Boolean.new.cast(options[:forward])

    (options[:forward_to_domains] || [target_account.domain]).filter_map { |domain| TagManager.instance.normalize_domain(domain) }.uniq
  end

  def reported_status_ids(source_account, target_account, ids)
    return AccountStatusesFilter.new(target_account, source_account).reportable_status_ids(ids, require_all: true) if source_account.local?

    # Deleted posts are eligible; a missing post must not invalidate a report.
    Report.read do |db|
      ReportQueries::RemoteStatusIds.call(db, target_id: target_account.id, domain: source_account.domain, ids: ids.map(&:to_i))
    end
  end
end
