# frozen_string_literal: true

class Admin::AccountAction < Admin::BaseAction
  TYPES = %w(
    none
    disable
    sensitive
    silence
    suspend
  ).freeze

  attr_accessor :target_account,
                :warning_preset_id

  attribute :include_statuses, :boolean, default: true
  attribute :include_rule_violations, :boolean, default: true

  alias include_statuses? include_statuses

  validates :target_account, presence: true

  class << self
    def types_for_account(account)
      if account.local?
        TYPES
      else
        TYPES - %w(none disable)
      end
    end

    def disabled_types_for_account(account)
      if account.suspended_locally?
        %w(silence suspend)
      elsif account.silenced?
        %w(silence)
      end
    end

    def i18n_scope
      :activerecord
    end
  end

  private

  def process_action!
    verify_report!

    ApplicationRecord.transaction do
      handle_type!
      process_strike!
      create_log!
      process_reports!
    end

    process_notification!
    process_queue!
  end

  def verify_report!
    return unless with_report?

    # Verify the report before account changes or constructing a warning.
    authorize(report, :show?)
    raise Mastodon::Persistence::RecordNotFound unless report.target_account_id == target_account.id
  end

  def handle_type!
    case type
    when 'disable'
      handle_disable!
    when 'sensitive'
      handle_sensitive!
    when 'silence'
      handle_silence!
    when 'suspend'
      handle_suspend!
    end
  end

  def process_reports!
    # If we're doing "mark as resolved" on a single report,
    # then we want to keep other reports open in case they
    # contain new actionable information.
    #
    # Otherwise, we will mark all unresolved reports about
    # the account as resolved.

    reports.each do |report|
      authorize(report, :update?)
      log_action(:resolve, report)
      report.resolve!(current_account)
    end
  end

  def handle_disable!
    authorize(target_account.user, :disable?)
    log_action(:disable, target_account.user)
    user = target_account.user
    UserSecurity::LoginAccess.disable!(user) if user
  end

  def handle_sensitive!
    authorize(target_account, :sensitive?)
    log_action(:sensitive, target_account)
    target_account.sensitize!
  end

  def handle_silence!
    authorize(target_account, :silence?)
    log_action(:silence, target_account)
    target_account.silence!
  end

  def handle_suspend!
    authorize(target_account, :suspend?)
    log_action(:suspend, target_account)
    AccountLifecycle::Availability.suspend!(target_account, origin: :local)
  end

  def create_log!
    # A log entry is only interesting if the warning contains
    # custom text from someone. Otherwise it's just noise.
    log_action(:create, @warning) if @warning&.text.present? && type == 'none'
  end

  def text_for_warning
    [warning_preset_text, text].compact.join("\n\n")
  end

  def queue_suspension_worker!
    Admin::SuspensionWorker.perform_async(target_account.id)
  end

  def process_queue!
    queue_suspension_worker! if type == 'suspend'
  end

  def status_ids
    report.status_ids if with_report? && include_statuses?
  end

  def reports
    @reports ||= if type == 'none'
                   with_report? ? [report] : []
                 else
                   Report.open_for_target(target_account.id)
                 end
  end

  def warning_preset_text
    @warning_preset_text ||= AccountWarningPreset.text_for_moderation!(warning_preset_id) if warning_preset_id.present?
  end
end
