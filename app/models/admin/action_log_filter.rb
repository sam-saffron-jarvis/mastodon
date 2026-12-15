# frozen_string_literal: true

class Admin::ActionLogFilter
  KEYS = %i(
    action_type
    account_id
    target_account_id
    target_domain
    target_tag
  ).freeze

  INSTANCE_TARGET_TYPES = %w(
    DomainBlock
    DomainAllow
    Instance
    UnavailableDomain
  ).freeze

  ACTION_TYPE_MAP = {
    approve_appeal: { target_type: 'Appeal', action: 'approve' }.freeze,
    reject_appeal: { target_type: 'Appeal', action: 'reject' }.freeze,
    assigned_to_self_report: { target_type: 'Report', action: 'assigned_to_self' }.freeze,
    change_email_user: { target_type: 'User', action: 'change_email' }.freeze,
    change_role_user: { target_type: 'User', action: 'change_role' }.freeze,
    confirm_user: { target_type: 'User', action: 'confirm' }.freeze,
    approve_user: { target_type: 'User', action: 'approve' }.freeze,
    reject_user: { target_type: 'User', action: 'reject' }.freeze,
    create_account_warning: { target_type: 'AccountWarning', action: 'create' }.freeze,
    create_announcement: { target_type: 'Announcement', action: 'create' }.freeze,
    create_custom_emoji: { target_type: 'CustomEmoji', action: 'create' }.freeze,
    create_domain_allow: { target_type: 'DomainAllow', action: 'create' }.freeze,
    create_domain_block: { target_type: 'DomainBlock', action: 'create' }.freeze,
    create_email_domain_block: { target_type: 'EmailDomainBlock', action: 'create' }.freeze,
    create_ip_block: { target_type: 'IpBlock', action: 'create' }.freeze,
    create_relay: { target_type: 'Relay', action: 'create' }.freeze,
    create_unavailable_domain: { target_type: 'UnavailableDomain', action: 'create' }.freeze,
    create_user_role: { target_type: 'UserRole', action: 'create' }.freeze,
    create_canonical_email_block: { target_type: 'CanonicalEmailBlock', action: 'create' }.freeze,
    demote_user: { target_type: 'User', action: 'demote' }.freeze,
    destroy_account: { target_type: 'Account', action: 'destroy' }.freeze,
    destroy_announcement: { target_type: 'Announcement', action: 'destroy' }.freeze,
    destroy_collection: { target_type: 'Collection', action: 'destroy' }.freeze,
    destroy_custom_emoji: { target_type: 'CustomEmoji', action: 'destroy' }.freeze,
    destroy_domain_allow: { target_type: 'DomainAllow', action: 'destroy' }.freeze,
    destroy_domain_block: { target_type: 'DomainBlock', action: 'destroy' }.freeze,
    destroy_ip_block: { target_type: 'IpBlock', action: 'destroy' }.freeze,
    destroy_relay: { target_type: 'Relay', action: 'destroy' }.freeze,
    disable_sign_in_token_user: { target_type: 'User', action: 'disable_sign_in_token' }.freeze,
    destroy_email_domain_block: { target_type: 'EmailDomainBlock', action: 'destroy' }.freeze,
    destroy_instance: { target_type: 'Instance', action: 'destroy' }.freeze,
    destroy_unavailable_domain: { target_type: 'UnavailableDomain', action: 'destroy' }.freeze,
    destroy_status: { target_type: 'Status', action: 'destroy' }.freeze,
    destroy_user_role: { target_type: 'UserRole', action: 'destroy' }.freeze,
    destroy_canonical_email_block: { target_type: 'CanonicalEmailBlock', action: 'destroy' }.freeze,
    disable_2fa_user: { target_type: 'User', action: 'disable_2fa' }.freeze,
    disable_custom_emoji: { target_type: 'CustomEmoji', action: 'disable' }.freeze,
    disable_user: { target_type: 'User', action: 'disable' }.freeze,
    disable_relay: { target_type: 'Relay', action: 'disable' }.freeze,
    enable_custom_emoji: { target_type: 'CustomEmoji', action: 'enable' }.freeze,
    enable_user: { target_type: 'User', action: 'enable' }.freeze,
    enable_relay: { target_type: 'Relay', action: 'enable' }.freeze,
    enable_sign_in_token_user: { target_type: 'User', action: 'enable_sign_in_token' }.freeze,
    memorialize_account: { target_type: 'Account', action: 'memorialize' }.freeze,
    promote_user: { target_type: 'User', action: 'promote' }.freeze,
    publish_terms_of_service: { target_type: 'TermsOfService', action: 'publish' }.freeze,
    remove_avatar_user: { target_type: 'User', action: 'remove_avatar' }.freeze,
    remove_header_user: { target_type: 'User', action: 'remove_header' }.freeze,
    reopen_report: { target_type: 'Report', action: 'reopen' }.freeze,
    resend_user: { target_type: 'User', action: 'resend' }.freeze,
    reset_password_user: { target_type: 'User', action: 'reset_password' }.freeze,
    resolve_report: { target_type: 'Report', action: 'resolve' }.freeze,
    sensitive_account: { target_type: 'Account', action: 'sensitive' }.freeze,
    silence_account: { target_type: 'Account', action: 'silence' }.freeze,
    suspend_account: { target_type: 'Account', action: 'suspend' }.freeze,
    unassigned_report: { target_type: 'Report', action: 'unassigned' }.freeze,
    unsensitive_account: { target_type: 'Account', action: 'unsensitive' }.freeze,
    unsilence_account: { target_type: 'Account', action: 'unsilence' }.freeze,
    unsuspend_account: { target_type: 'Account', action: 'unsuspend' }.freeze,
    update_announcement: { target_type: 'Announcement', action: 'update' }.freeze,
    update_collection: { target_type: 'Collection', action: 'update' }.freeze,
    update_domain_block: { target_type: 'DomainBlock', action: 'update' }.freeze,
    update_custom_emoji: { target_type: 'CustomEmoji', action: 'update' }.freeze,
    update_report: { target_type: 'Report', action: 'update' }.freeze,
    update_status: { target_type: 'Status', action: 'update' }.freeze,
    update_user_role: { target_type: 'UserRole', action: 'update' }.freeze,
    update_ip_block: { target_type: 'IpBlock', action: 'update' }.freeze,
    unblock_email_account: { target_type: 'Account', action: 'unblock_email' }.freeze,
    update_tag: { target_type: 'Tag', action: 'update' }.freeze,
    create_username_block: { target_type: 'UsernameBlock', action: 'create' }.freeze,
    update_username_block: { target_type: 'UsernameBlock', action: 'update' }.freeze,
    destroy_username_block: { target_type: 'UsernameBlock', action: 'destroy' }.freeze,
  }.freeze

  def initialize(params)
    @params = params.to_h.symbolize_keys
  end

  def page(number, subscriptions_only: false)
    parts, binds = query_filters
    parts << :from_subscription if subscriptions_only
    limit = Kaminari.config.default_per_page
    offset = ([number.to_i, 1].max - 1) * limit

    total, records = Admin::ActionLog.read do |db|
      count = Admin::ActionLogQueries::ReviewCount.variant(*parts).call(db, **binds)
      logs = if offset < count
               rows = Admin::ActionLogQueries::ReviewPage.variant(*parts, :offset).call(db, **binds, limit:, offset:)
               Admin::ActionLog.for_display(db, rows)
             else
               []
             end
      [count, logs]
    end
    Kaminari.paginate_array(records, total_count: total, limit:, offset:)
  end

  def recent(limit:)
    parts, binds = query_filters
    Admin::ActionLog.read do |db|
      rows = Admin::ActionLogQueries::ReviewPage.variant(*parts).call(db, **binds, limit:)
      Admin::ActionLog.for_display(db, rows)
    end
  end

  private

  def query_filters
    parts = []
    binds = {}
    @params.except(:page).each do |key, value|
      next if value.blank?

      value = value.to_s.strip
      case key
      when :action_type
        type = ACTION_TYPE_MAP[value.to_sym]
        raise Mastodon::InvalidParameterError, "Unknown action type: #{value}" unless type

        parts << :by_action_type
        binds[:action] = type[:action]
        binds[:action_target_type] = type[:target_type]
      when :account_id
        parts << :by_actor
        binds[:account_id] = value.to_i
      when :target_account_id
        parts << :about_account
        binds[:target_account_id] = value.to_i
      when :target_domain
        parts << :about_domain
        binds[:domain] = TagManager.instance.normalize_domain(value).to_s
        binds[:domain_target_types] = INSTANCE_TARGET_TYPES
      when :target_tag
        parts << :about_tag
        binds[:tag] = value
      else
        raise Mastodon::InvalidParameterError, "Unknown filter: #{key}"
      end
    end
    [parts, binds]
  end
end
