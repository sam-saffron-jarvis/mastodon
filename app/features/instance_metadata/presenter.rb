# frozen_string_literal: true

module InstanceMetadata
  class Presenter < InstancePresenter
    SETTING_NAMES = %w(
      site_title site_short_description status_page_url site_contact_username site_contact_email
      thumbnail_description local_live_feed_access remote_live_feed_access local_topic_feed_access
      remote_topic_feed_access registrations_mode require_invite_text min_age closed_registrations_message wrapstodon
    ).freeze
    UPLOAD_NAMES = %w(thumbnail app_icon).freeze

    class Contact < ActiveModelSerializers::Model
      attributes :email, :account
    end

    class RuleData < ActiveModelSerializers::Model
      attributes :id, :text, :hint, :translations
    end

    TranslationData = Data.define(:language, :text, :hint)
    private_constant :RuleData, :TranslationData

    def initialize
      super
      @setting_keys = SETTING_NAMES.index_with { |key| Setting.cache_key(key) }
      @cached = Rails.cache.read_multi(*@setting_keys.values, *UPLOAD_NAMES.map { |name| upload_key(name) })
      load_rows
    end

    def wrapstodon
      AnnualReport.current_campaign(enabled: setting('wrapstodon'))
    end

    def setting(key)
      cache_key = @setting_keys[key]
      return super unless cache_key

      read_cached(cache_key) do
        row = @settings[key]
        row ? Setting.decode_value(row.value) : Setting.default_settings[key]
      end
    end

    def terms_of_service?
      @terms_present
    end

    def rules
      @rules.map do |row|
        translations = row.translations.map { |translation| TranslationData.new(*translation.values_at('language', 'text', 'hint')) }
        RuleData.new(id: row.id, text: row.text, hint: row.hint, translations:)
      end
    end

    def thumbnail
      @thumbnail ||= upload('thumbnail')
    end

    def app_icon
      return @app_icon if defined?(@app_icon)

      @app_icon = upload('app_icon')
    end

    def contact
      @contact ||= build_contact
    end

    private

    def build_contact
      row = @contact_row
      unless @contact_handle_cached
        # The persisted handle is a YAML setting, so look up the account only
        # after a cold settings read has made the handle available.
        params = contact_params(setting('site_contact_username'))
        row = Account.read { |db| Queries::Contact.call(db, **params) } if params
      end

      Contact.new(email: setting('site_contact_email'), account: contact_account(row))
    end

    def load_rows
      settings = relevant_setting_names.reject { |name| @cached.key?(@setting_keys.fetch(name)) }
      uploads = UPLOAD_NAMES.reject { |name| @cached.key?(upload_key(name)) }
      handle_key = @setting_keys.fetch('site_contact_username')
      @contact_handle_cached = @cached.key?(handle_key)
      contact = contact_params(@cached.fetch(handle_key)) if @contact_handle_cached

      rows = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        db.pipeline do |batch|
          [batch.call(Queries::Rules), batch.call(Queries::TermsPresent),
           (batch.call(Queries::Settings, names: settings) if settings.any?),
           (batch.call(Queries::Uploads, names: uploads) if uploads.any?),
           (batch.call(Queries::Contact, **contact) if contact)]
        end.map { |result| result&.value }
      end
      @rules, @terms_present, setting_rows, upload_rows, @contact_row = rows
      @settings = setting_rows ? setting_rows.index_by(&:var) : {}
      @uploads = upload_rows ? upload_rows.index_by(&:var) : {}
    end

    def relevant_setting_names
      names = SETTING_NAMES
      mode_key = @setting_keys.fetch('registrations_mode')
      if @cached.key?(mode_key)
        mode = @cached.fetch(mode_key)
        names -= ['require_invite_text'] unless mode == 'approved'
        names -= ['closed_registrations_message'] unless mode == 'none' || Rails.configuration.x.single_user_mode
      end

      names -= ['thumbnail_description'] if @cached.key?(upload_key('thumbnail')) && !@cached[upload_key('thumbnail')]
      names
    end

    def contact_params(handle)
      username, domain = ContactPresenter.account_address(handle)
      return if username.blank? || domain == 'handle.invalid'

      { username: username.downcase, domain: domain&.downcase }
    end

    def contact_account(row)
      return unless row

      Account.instantiate(row.account_attributes).tap do |account|
        account.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
      end
    end

    def upload_key(name)
      "site_uploads/#{name}"
    end

    def upload(name)
      read_cached(upload_key(name)) do
        row = @uploads[name]
        SiteUpload.instantiate(row.attributes) if row
      end
    end

    def read_cached(key, &block)
      return @cached[key] if @cached.key?(key)

      # Keep the stock key and fetch/write policy, including cached nil values.
      Rails.cache.fetch(key, &block)
    end
  end
end
