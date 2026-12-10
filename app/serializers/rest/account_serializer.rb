# frozen_string_literal: true

class REST::AccountSerializer < ActiveModel::Serializer
  include RoutingHelper
  include FormattingHelper

  # Please update `app/javascript/mastodon/api_types/accounts.ts` when making changes to the attributes

  attributes :id, :username, :acct, :display_name, :locked, :bot, :discoverable, :indexable, :group, :created_at,
             :note, :url, :uri, :avatar, :avatar_static, :avatar_description, :header, :header_static, :header_description,
             :followers_count, :following_count, :statuses_count, :last_status_at, :hide_collections,
             :show_media, :show_media_replies, :show_featured

  has_one :moved_to_account, key: :moved, serializer: REST::AccountSerializer, if: :moved_and_not_nested?

  has_many :emojis, serializer: REST::CustomEmojiSerializer

  attribute :suspended, if: :unavailable?
  attribute :silenced, key: :limited, if: :silenced?
  attribute :noindex, if: :local?

  attribute :memorial, if: :memorial?

  attribute :feature_approval
  attribute :email_subscriptions, if: :email_subscriptions_available?

  attribute :invalid_handle, if: :invalid_handle?

  class AccountDecorator < SimpleDelegator
    def self.model_name
      Account.model_name
    end

    def moved?
      false
    end
  end

  class RoleSerializer < ActiveModel::Serializer
    attributes :id, :name, :color

    def id
      object.id.to_s
    end
  end

  has_many :roles, serializer: RoleSerializer, if: :local?

  class FieldSerializer < ActiveModel::Serializer
    include FormattingHelper

    attributes :name, :value, :verified_at

    def value
      account_field_value_format(object)
    end
  end

  has_many :fields

  def id
    object.id.to_s
  end

  def acct
    object.pretty_acct
  end

  def note
    object.unavailable? ? '' : account_bio_format(object)
  end

  def url
    ActivityPub::TagManager.instance.url_for(object) || ActivityPub::TagManager.instance.uri_for(object)
  end

  def uri
    ActivityPub::TagManager.instance.uri_for(object)
  end

  def avatar
    full_asset_url(object.unavailable? ? object.avatar.default_url : object.avatar_original_url)
  end

  def avatar_static
    full_asset_url(object.unavailable? ? object.avatar.default_url : object.avatar_static_url)
  end

  def avatar_description
    object.unavailable? ? '' : object.avatar_description
  end

  def header
    full_asset_url(object.unavailable? ? object.header.default_url : object.header_original_url)
  end

  def header_static
    full_asset_url(object.unavailable? ? object.header.default_url : object.header_static_url)
  end

  def header_description
    object.unavailable? ? '' : object.header_description
  end

  def created_at
    object.created_at.midnight.as_json
  end

  def followers_count
    instance_options[:quote_render]&.load(object, :account_stat)
    object.followers_count
  end

  def last_status_at
    object.last_status_at&.to_date&.iso8601
  end

  def display_name
    object.unavailable? ? '' : object.display_name
  end

  def locked
    object.unavailable? ? false : object.locked
  end

  def bot
    object.unavailable? ? false : object.bot
  end

  def discoverable
    object.unavailable? ? false : object.discoverable
  end

  def indexable
    object.unavailable? ? false : object.indexable
  end

  def moved_to_account
    object.unavailable? ? nil : AccountDecorator.new(object.moved_to_account)
  end

  def emojis
    return [] if object.unavailable?

    source = instance_options[:emoji_read_source] || instance_options[:home_render_reads]
    source ? object.emojis(source:) : object.emojis
  end

  def fields
    object.unavailable? ? [] : object.fields
  end

  def suspended
    object.unavailable?
  end

  def silenced
    object.silenced?
  end

  def memorial
    object.memorial?
  end

  def username
    object.pretty_username
  end

  def invalid_handle
    object.invalidated_username?
  end
  alias invalid_handle? invalid_handle

  def roles
    unless object.unavailable?
      instance_options[:quote_render]&.load(object, :user)
      user = object.user
    end
    return [] unless user

    [displayed_role(user)].compact.filter(&:highlighted?)
  end

  def noindex
    render = instance_options[:quote_render]
    render&.load(object, :user)
    source = instance_options[:home_render_reads] || render&.settings_read_source(object)
    if source || instance_options[:everyone_role_loader] || instance_options[:native_status_writer]
      object.user&.settings&.[]('noindex') { Setting['noindex', source: source || HomeTimelineDatabase] }
    else
      object.user_prefers_noindex?
    end
  end

  delegate :unavailable?, :silenced?, :local?, :memorial?, to: :object

  def moved_and_not_nested?
    object.moved?
  end

  def feature_approval
    {
      automatic: object.feature_policy_as_keys(:automatic),
      manual: object.feature_policy_as_keys(:manual),
      current_user: object.feature_policy_for_account(current_user&.account, follow_source: instance_options[:follow_read_source] || instance_options[:home_render_reads]),
    }
  end

  def email_subscriptions_available?
    return false unless Rails.application.config.x.email_subscriptions

    source = instance_options[:home_status_page] ? HomeTimelineDatabase : instance_options[:settings_read_source] || instance_options[:quote_render]&.settings_read_source(object)
    source ? Setting['email_subscriptions', source:] : Setting.email_subscriptions
  end

  def email_subscriptions
    user = object.user
    loader = instance_options[:everyone_role_loader]
    if (reads = instance_options[:home_render_reads]) && user
      displayed_role(user).can?(:manage_email_subscriptions) { reads.everyone_role } && user.email_subscriptions_enabled?
    elsif user && user.role_id.nil? && loader
      loader.call.can?(:manage_email_subscriptions) && object.user_email_subscriptions_enabled?
    else
      object.user_can?(:manage_email_subscriptions) && object.user_email_subscriptions_enabled?
    end
  end

  private

  def displayed_role(user)
    if user && user.role_id.nil?
      reads = instance_options[:home_render_reads]
      return reads.everyone_role if reads

      loader = instance_options[:everyone_role_loader]
      return loader.call if loader

      if (render = instance_options[:quote_render])
        return render.everyone_role(object, user) { user.role }
      end
    end

    user&.role
  end
end
