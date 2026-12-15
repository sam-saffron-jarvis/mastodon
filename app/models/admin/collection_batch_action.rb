# frozen_string_literal: true

class Admin::CollectionBatchAction < Admin::BaseAction
  TYPES = %w(
    report
    remove_from_report
  ).freeze

  attr_accessor :collection_ids

  private

  def process_action!
    return if collection_ids.blank?

    case type
    when 'report'
      add_to_report!
    when 'remove_from_report'
      handle_remove_from_report!
    end
  end

  def add_to_report!
    if with_report?
      @report.add_collection_evidence!(selected_ids(@report.target_account_id))
    else
      account = Collection.find_one(collection_ids.first).account
      @report = Report.create!(account: current_account, target_account: account, collection_ids: selected_ids(account.id))
    end
    @report_id = @report.id
  end

  def handle_remove_from_report!
    return unless with_report?

    @report.remove_collection_evidence!(selected_ids(@report.target_account_id))
  end

  def selected_ids(target_account_id)
    Report.owned_collection_ids(target_account_id, collection_ids)
  end
end
