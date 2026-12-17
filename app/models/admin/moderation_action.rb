# frozen_string_literal: true

class Admin::ModerationAction < Admin::BaseAction
  TYPES = %w(
    delete
    mark_as_sensitive
  ).freeze

  validates :report_id, presence: true

  attr_accessor :warning_preset_id

  attribute :include_rule_violations, :boolean, default: true

  # Whether to include statuses in the strike sent to the user
  attribute :include_statuses, :boolean, default: true
  alias include_statuses? include_statuses

  private

  def status_ids
    @reviewed_status_ids
  end

  def process_action!
    # Resolving the report refreshes it from the database. Evidence added or
    # removed during this action must not change its warning or removal jobs.
    @reviewed_status_ids = report.status_ids.dup.freeze

    case type
    when 'delete'
      handle_delete!
    when 'mark_as_sensitive'
      handle_mark_as_sensitive!
    end
  end

  def handle_delete!
    collections = report.reported_collections
    statuses = ReportEvidence.statuses(status_ids)
    statuses.each { |status| authorize([:admin, status], :destroy?) }
    collections.each { |collection| authorize([:admin, collection], :destroy?) }

    ApplicationRecord.transaction do
      delete_statuses!(statuses)
      delete_collections!(collections)

      resolve_report!
      process_strike!(:delete_statuses)

      create_tombstones!(statuses + collections) unless target_account.local?
    end

    process_notification!

    RemovalWorker.push_bulk(status_ids) { |status_id| [status_id, { 'preserve' => target_account.local?, 'immediate' => !target_account.local? }] }
  end

  def handle_mark_as_sensitive!
    collections = report.reported_collections
    collections.each { |collection| authorize([:admin, collection], :update?) }

    # Can't use a transaction here because UpdateStatusService queues
    # Sidekiq jobs
    mark_statuses_as_sensitive!
    mark_collections_as_sensitive!(collections)

    resolve_report!
    process_strike!(:mark_statuses_as_sensitive)
    process_notification!
  end

  def delete_statuses!(statuses)
    statuses.each do |status|
      Posting::Discard.call(status, include_already_discarded: true)
      log_action(:destroy, status)
    end
  end

  def delete_collections!(collections)
    collections.each do |collection|
      collection.destroy!
      log_action(:destroy, collection)
    end
  end

  def create_tombstones!(records)
    records.each { |record| Tombstone.find_or_create_by(uri: record.uri, account: target_account, by_moderator: true) }
  end

  def mark_statuses_as_sensitive!
    representative_account = Account.representative

    ReportEvidence.for_review(status_ids).reverse_each do |status|
      next if status.account_id != target_account.id || status.discarded? || !(status.with_media? || status.with_preview_card?)

      authorize([:admin, status], :update?)

      if target_account.local?
        UpdateStatusService.new.call(status, representative_account.id, sensitive: true)
      elsif !mark_remote_sensitive(status)
        next
      end

      log_action(:update, status)
    end
  end

  # Remote moderation is local metadata, not an edit by the remote author.
  def mark_remote_sensitive(status)
    Status.write do |db|
      next false unless status.lock_for_edit(db) && (status.with_media? || status.with_preview_card?)

      status.sensitive = true
      Posting::Revision.call(status)
    end
  end

  def mark_collections_as_sensitive!(collections)
    collections.each do |collection|
      UpdateCollectionService.new.call(collection, sensitive: true)

      log_action(:update, collection)
    end
  end

  def resolve_report!
    report.resolve!(current_account)
    log_action(:resolve, report)
  end

  def target_account
    report.target_account
  end

  def text_for_warning
    [warning_preset_text, text].compact.join("\n\n")
  end

  def warning_preset_text
    @warning_preset_text ||= AccountWarningPreset.text_for_moderation!(warning_preset_id) if warning_preset_id.present?
  end
end
