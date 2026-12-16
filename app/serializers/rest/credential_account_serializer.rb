# frozen_string_literal: true

class REST::CredentialAccountSerializer < REST::AccountSerializer
  attributes :source, :state

  has_one :role, serializer: REST::RoleSerializer

  def source
    user = object.user

    {
      privacy: user.setting_default_privacy,
      sensitive: user.settings.default_sensitive,
      language: user.settings.default_language,
      note: object.note,
      fields: object.fields.map(&:to_h),
      follow_requests_count: FollowRequests.capped_count(object.id),
      hide_collections: object.hide_collections,
      discoverable: object.discoverable,
      indexable: object.indexable,
      attribution_domains: object.attribution_domains,
      quote_policy: user.setting_default_quote_policy,
    }
  end

  def role
    object.user_role
  end

  def state
    error = object.user.nonfunctional_reason

    {
      functional: object.user.functional?,
      confirmed: object.user.confirmed?,
      approved: object.user.approved?,
      error_code: error,
      error: error.nil? ? nil : I18n.t(error, scope: 'accounts.api_errors'),
    }
  end
end
