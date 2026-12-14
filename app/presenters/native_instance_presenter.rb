# frozen_string_literal: true

class NativeInstancePresenter < InstancePresenter
  Queries = NativeInstanceQueries
  SETTING_NAMES = %w(
    site_title site_short_description status_page_url site_contact_username site_contact_email
    thumbnail_description local_live_feed_access remote_live_feed_access local_topic_feed_access
    remote_topic_feed_access registrations_mode require_invite_text min_age closed_registrations_message
  ).freeze
  DIRECT_SETTING_NAMES = (SETTING_NAMES + ['wrapstodon']).freeze
  UPLOAD_NAMES = %w(thumbnail app_icon).freeze

  class Contact < ActiveModelSerializers::Model
    attributes :email, :account
  end

  class RuleData < ActiveModelSerializers::Model
    attributes :id, :text, :hint, :translations
  end

  TranslationData = Data.define(:language, :text, :hint)
  private_constant :RuleData, :TranslationData

  def self.direct_connection?
    return false unless HomeTimelineDatabase.status_creation_reader_available?(Setting)
    return true if Mastodon::QsqlRuntime.ar_free?

    pool = Setting.connection_pool if Setting.respond_to?(:connection_pool)
    return false unless pool

    [Rule, RuleTranslation, TermsOfService, Setting, SiteUpload].all? do |model|
      model.respond_to?(:connection_pool) && model.connection_pool.equal?(pool) &&
        !model.current_scope && !model.global_current_scope && !model.default_scopes?
    end
  end

  def initialize(direct: false)
    super()
    @direct = direct
    @setting_names = direct ? DIRECT_SETTING_NAMES : SETTING_NAMES
    @setting_keys = @setting_names.index_with { |key| Setting.cache_key(key) }
    @cached = Rails.cache.read_multi(*@setting_keys.values, *UPLOAD_NAMES.map { |name| upload_key(name) })
    load_rows
  end

  def supports_direct_render?
    return false unless @settings

    # Nonempty contact and attachment serializers are left on stock. This
    # check does not populate the caches with substitutes for their models.
    handle_key = @setting_keys.fetch('site_contact_username')
    handle = @cached.fetch(handle_key) do
      row = @settings['site_contact_username']
      row ? Setting.decode_value(row.value) : Setting.default_settings['site_contact_username']
    end
    handle.is_a?(String) && handle.strip.empty? && UPLOAD_NAMES.none? { |name| @cached.fetch(upload_key(name)) { @uploads[name] } }
  end

  def wrapstodon
    @direct ? AnnualReport.current_campaign(enabled: setting('wrapstodon')) : super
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
    return @rules.map { |row| direct_rule(row) } if @direct

    @rules.map do |row|
      Rule.instantiate(row.attributes).tap do |rule|
        rule.preload_translations(row.translations.map { |attributes| RuleTranslation.instantiate(attributes) })
      end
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
    return Contact.new(email: setting('site_contact_email'), account: nil) if @direct

    row = @contact_row
    unless @contact_handle_cached
      # The persisted handle is a YAML setting, so look up the account only
      # after a cold settings read has made the handle available.
      params = contact_params(setting('site_contact_username'))
      row = Qsql.with { |db| Queries::Contact.call(db, **params) } if params
    end

    Contact.new(email: setting('site_contact_email'), account: contact_account(row))
  end

  def load_rows
    settings = relevant_setting_names.reject { |name| @cached.key?(@setting_keys.fetch(name)) }
    uploads = UPLOAD_NAMES.reject { |name| @cached.key?(upload_key(name)) }
    handle_key = @setting_keys.fetch('site_contact_username')
    @contact_handle_cached = @cached.key?(handle_key)
    contact = contact_params(@cached.fetch(handle_key)) if @contact_handle_cached && !@direct

    return if @direct && cached_assets_or_contact?(handle_key)

    rows = with_database do |db|
      db.pipeline do |batch|
        [batch.call(Queries::Rules), batch.call(Queries::TermsPresent),
         (batch.call(Queries::Settings, names: settings) if settings.any?),
         (batch.call(Queries::Uploads, names: uploads) if uploads.any?),
         (batch.call(Queries::Contact, **contact) if contact)]
      end.map { |result| result&.value }
    end
    return unless rows

    @rules, @terms_present, setting_rows, upload_rows, @contact_row = rows
    @settings = setting_rows ? setting_rows.index_by(&:var) : {}
    @uploads = upload_rows ? upload_rows.index_by(&:var) : {}
  end

  def cached_assets_or_contact?(handle_key)
    handle = @cached.fetch(handle_key, '')
    !handle.is_a?(String) || !handle.strip.empty? || UPLOAD_NAMES.any? { |name| @cached[upload_key(name)] }
  end

  def relevant_setting_names
    names = @setting_names
    mode_key = @setting_keys.fetch('registrations_mode')
    if @cached.key?(mode_key)
      mode = @cached.fetch(mode_key)
      names -= ['require_invite_text'] unless mode == 'approved'
      names -= ['closed_registrations_message'] unless mode == 'none' || Rails.configuration.x.single_user_mode
    end

    names -= ['thumbnail_description'] if @cached.key?(upload_key('thumbnail')) && !@cached[upload_key('thumbnail')]
    names
  end

  def with_database(&block)
    if @direct
      HomeTimelineDatabase.read_status_creation(Setting, &block)
    else
      Qsql.with(&block)
    end
  end

  def direct_rule(row)
    attributes = row.attributes
    translations = row.translations.map do |translation|
      TranslationData.new(*translation.values_at('language', 'text', 'hint'))
    end
    RuleData.new(id: attributes.fetch('id'), text: attributes.fetch('text'), hint: attributes.fetch('hint'), translations:)
  end

  def contact_params(handle)
    username, domain = ContactPresenter.account_address(handle)
    return if username.blank? || domain == 'handle.invalid'

    { username: username.downcase, domain: domain&.downcase }
  end

  def contact_account(row)
    return unless row

    Account.instantiate(row.attributes).tap do |account|
      account.association(:account_stat).target = row.stat_attributes && AccountStat.instantiate(row.stat_attributes)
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
