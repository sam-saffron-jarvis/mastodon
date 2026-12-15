# frozen_string_literal: true

class Admin::StatusBatchAction < Admin::BaseAction
  TYPES = %w(
    report
    remove_from_report
  ).freeze

  attr_accessor :status_ids

  private

  def process_action!
    return if status_ids.empty?

    case type
    when 'report'
      handle_report!
    when 'remove_from_report'
      handle_remove_from_report!
    end
  end

  def handle_report!
    if with_report?
      @report.add_status_evidence!(allowed_status_ids(@report.target_account))
    else
      status = Report.evidence_statuses(status_ids).first
      raise Mastodon::Persistence::RecordNotFound, 'No selected status exists' unless status

      account = status.account
      @report = Report.create!(account: current_account, target_account: account, status_ids: allowed_status_ids(account))
    end

    @report_id = @report.id
  end

  def handle_remove_from_report!
    return unless with_report?

    report.remove_status_evidence!(status_ids.filter_map { |id| Status.cast_id(id) })
  end

  def allowed_status_ids(account)
    Admin::AccountStatusesFilter.new(account, current_account).reportable_status_ids(status_ids)
  end
end
