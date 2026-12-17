# frozen_string_literal: true

class REST::PreferencesSerializer < ActiveModel::Serializer
  attribute :posting_default_privacy, key: 'posting:default:visibility'
  attribute :posting_default_sensitive, key: 'posting:default:sensitive'
  attribute :posting_default_language, key: 'posting:default:language'
  attribute :posting_default_quote_policy, key: 'posting:default:quote_policy'

  attribute :reading_default_sensitive_media, key: 'reading:expand:media'
  attribute :reading_default_sensitive_text, key: 'reading:expand:spoilers'
  attribute :reading_autoplay_gifs, key: 'reading:autoplay:gifs'

  attribute :displaying_own_boosts, key: 'displaying:own:boosts'
  attribute :displaying_own_posts, key: 'displaying:own:posts'

  def posting_default_privacy
    object.user.setting_default_privacy
  end

  def posting_default_quote_policy
    object.user.setting_default_quote_policy
  end

  def posting_default_sensitive
    object.user.settings.default_sensitive
  end

  def posting_default_language
    object.user.preferred_posting_language
  end

  def reading_default_sensitive_media
    object.user.settings['web.display_media']
  end

  def reading_default_sensitive_text
    object.user.settings['web.expand_content_warnings']
  end

  def reading_autoplay_gifs
    object.user.settings['web.auto_play']
  end

  def displaying_own_boosts
    object.user.settings.display_own_boosts
  end

  def displaying_own_posts
    object.user.settings.display_own_posts
  end
end
