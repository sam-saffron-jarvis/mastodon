# frozen_string_literal: true

class Settings::Preferences::PostingDefaultsController < Settings::Preferences::BaseController
  private

  def split_default_privacy
    case current_user.setting_default_privacy
    when 'public', 'unlisted'
      'public'
    else
      'private'
    end
  end
  helper_method :split_default_privacy

  def split_default_privacy_discoverable?
    current_user.setting_default_privacy == 'public'
  end
  helper_method :split_default_privacy_discoverable?

  def after_update_redirect_path
    settings_preferences_posting_defaults_path
  end

  def user_params
    attributes = params.expect(user: [:locale, :time_zone, chosen_languages: [], settings_attributes: UserSettings.keys + %w(split_default_privacy split_default_privacy_discoverable)])
    settings = attributes[:settings_attributes]
    return attributes unless settings

    if (default_privacy = settings.delete(:split_default_privacy))
      discoverable = settings.delete(:split_default_privacy_discoverable)
      default_privacy = 'unlisted' if default_privacy == 'public' && !ActiveModel::Type::Boolean.new.cast(discoverable)
      settings[:default_privacy] = default_privacy
    end

    settings[:default_quote_policy] = 'nobody' if settings[:default_privacy] == 'private'
    attributes
  end
end
