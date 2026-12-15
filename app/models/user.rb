# frozen_string_literal: true

require 'devise/omniauth'

# == Schema Information
#
# Table name: users
#
# Explicit qsql value object replacing the User ActiveRecord model.
# All SQL lives in UserQueries; Devise-compatible public methods are kept.
class User
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include GlobalID::Identification
  include PlainModelAssociations
  include LanguagesHelper
  include Redisable
  include User::Activity
  include User::Confirmation
  include User::HasSettings
  include User::LdapAuthenticable
  include User::Omniauthable
  include User::PamAuthenticable
  include User::SignInToken

  COLUMN_NAMES = %w(
    id account_id age_verified_at approved chosen_languages confirmation_sent_at
    confirmation_token confirmed_at consumed_timestep created_at created_by_application_id
    current_sign_in_at disabled email encrypted_password invite_id last_emailed_at
    last_sign_in_at locale otp_backup_codes otp_required_for_login otp_secret
    require_tos_interstitial reset_password_sent_at reset_password_token role_id settings
    sign_in_count sign_in_token sign_in_token_sent_at sign_up_ip time_zone
    unconfirmed_email updated_at webauthn_id
  ).freeze

  IGNORED_COLUMNS = %w(encrypted_otp_secret encrypted_otp_secret_iv encrypted_otp_secret_salt skip_sign_in_token).freeze

  DEVISE_DEFAULTS = {
    confirm_within: 2.days,
    allow_unconfirmed_access_for: 2.days,
    reconfirmable: true,
    reset_password_within: 6.hours,
    reset_password_keys: [:email],
    confirmation_keys: [:email],
    authentication_keys: [:email],
    case_insensitive_keys: [:email],
    strip_whitespace_keys: [:email],
    send_email_changed_notification: true,
    send_password_change_notification: true,
    password_length: 8..72,
    email_regexp: /\A[^@\s]+@[^@\s]+\z/,
    sign_in_after_reset_password: true,
    sign_in_after_change_password: true,
    pepper: nil,
    stretches: 10,
    request_keys: [],
    params_authenticatable: true,
    http_authenticatable: false,
    skip_session_storage: [:http_auth],
    http_authentication_key: :email,
    otp_secret_length: 32,
    otp_allowed_drift: 30,
    otp_encrypted_attribute_options: {},
    otp_secret_encryption_key: nil,
    otp_backup_code_length: 16,
    otp_number_of_backup_codes: 10,
    remember_for: 2.weeks,
    extend_remember_period: false,
    rememberable_options: {},
    expire_all_remember_me_on_sign_out: true,
    timeout_in: 30.minutes,
    maximum_attempts: 5,
    lock_strategy: :failed_attempts,
    unlock_strategy: :both,
    unlock_in: 1.hour,
    unlock_keys: [:email],
    last_attempt_warning: true,
  }.freeze

  class ArrayType < ActiveModel::Type::Value
    def cast(value)
      return nil if value.nil?
      return value if value.is_a?(Array)

      str = value.to_s
      if str.start_with?('{') && str.end_with?('}')
        PG::TextDecoder::Array.new.decode(str)
      else
        str.split(',').map(&:strip).reject(&:empty?)
      end
    rescue StandardError
      []
    end
  end

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :age_verified_at, :datetime
  attribute :approved, :boolean, default: true
  attribute :chosen_languages, ArrayType.new
  attribute :confirmation_sent_at, :datetime
  attribute :confirmation_token, :string
  attribute :confirmed_at, :datetime
  attribute :consumed_timestep, :integer
  attribute :created_at, :datetime
  attribute :created_by_application_id, :integer, limit: 8
  attribute :current_sign_in_at, :datetime
  attribute :disabled, :boolean, default: false
  attribute :email, :string, default: ''
  attribute :encrypted_password, :string, default: ''
  attribute :invite_id, :integer, limit: 8
  attribute :last_emailed_at, :datetime
  attribute :last_sign_in_at, :datetime
  attribute :locale, :string
  attribute :otp_backup_codes, ArrayType.new
  attribute :otp_required_for_login, :boolean, default: false
  attribute :otp_secret, :string
  attribute :require_tos_interstitial, :boolean, default: false
  attribute :reset_password_sent_at, :datetime
  attribute :reset_password_token, :string
  attribute :role_id, :integer, limit: 8
  attribute :settings, :string
  attribute :sign_in_count, :integer, default: 0
  attribute :sign_in_token, :string
  attribute :sign_in_token_sent_at, :datetime
  attribute :sign_up_ip, :string
  attribute :time_zone, :string
  attribute :unconfirmed_email, :string
  attribute :updated_at, :datetime
  attribute :webauthn_id, :string

  attribute :external, :boolean, default: false
  attribute :bypass_registration_checks, :boolean, default: false
  attribute :date_of_birth, :date
  attribute :agreement, :boolean
  attribute :website, :string
  attribute :confirm_password, :string

  attr_accessor :registration_form_time, :password_confirmation, :otp_attempt
  attr_reader :password, :current_password
  attr_reader :invite_code, :sign_in_token_attempt, :current_account
  attr_writer :current_account

  class PreloadedAssociation
    attr_reader :name

    def initialize(name)
      @name = name
      @loaded = false
      @target = nil
    end

    def target = @target
    def target=(value)
      @loaded = true
      @target = value
    end
    def loaded? = @loaded
    def loaded! = @loaded = true
    def set_inverse_instance(record) = record
    def set_strict_loading(record) = record
    def klass = nil
    def reflection = nil
  end

  class Collection
    include Enumerable

    SCOPES = {
      confirmed: :confirmed,
      unconfirmed: :unconfirmed,
      pending: :pending,
      approved: :approved,
      disabled: :disabled,
      enabled: :enabled,
      account_available: :account_available,
    }.freeze

    def initialize(parts: [], binds: {}, order: nil, limit: nil, offset: nil, static_rows: nil)
      @parts = parts.dup
      @binds = binds.dup
      @order = order
      @limit_value = limit
      @offset_value = offset
      @loaded = static_rows
      @static_rows = !static_rows.nil?
    end

    def where(conditions = nil)
      return self if conditions.nil?

      dup_collection.tap { |c| c.send(:apply_conditions, conditions) }
    end

    def not(conditions = nil)
      dup_collection.tap { |c| c.send(:apply_negated_conditions, conditions) }
    end

    SCOPES.each do |name, fragment|
      define_method(name) do
        dup_collection.tap { |c| c.parts << fragment }
      end
    end

    def signed_in_recently
      dup_collection.tap do |c|
        c.parts << :signed_recently
        c.binds[:signed_cutoff] = User::Activity::ACTIVE_DURATION.ago
      end
    end

    def not_signed_in_recently
      dup_collection.tap do |c|
        c.parts << :not_signed_recently
        c.binds[:signed_cutoff] = User::Activity::ACTIVE_DURATION.ago
      end
    end

    def active
      confirmed.signed_in_recently.account_available
    end

    def recent
      order(id: :desc)
    end

    def order(ordering)
      key, direction = ordering.is_a?(Hash) && ordering.size == 1 ? ordering.first : [ordering, :asc]
      part = case [key.to_s, direction.to_s]
             when %w(id asc) then :id_ascending
             when %w(id desc) then :recent
             when %w(created_at asc) then :oldest_first
             when %w(created_at desc) then :newest_first
             when %w(updated_at desc) then :last_updated_first
             else raise ArgumentError, "unsupported User order #{ordering.inspect}"
             end
      dup_collection.tap do |scope|
        scope.parts.reject! { |item| %i(id_ascending recent oldest_first newest_first last_updated_first).include?(item) }
        scope.parts << part
      end
    end

    def limit(value)
      dup_collection.tap { |c| c.parts << :limit; c.binds[:limit] = value.to_i }
    end

    def offset(value)
      dup_collection.tap { |c| c.parts << :offset; c.binds[:offset] = value.to_i }
    end

    def includes(*)
      self
    end

    def joins(*)
      self
    end

    def preload(*)
      self
    end

    def references(*)
      self
    end

    def merge(other)
      self
    end

    def or(other)
      self
    end

    def find_each(&block)
      to_a.each(&block)
    end

    def find_in_batches(batch_size: 1000)
      to_a.each_slice(batch_size.to_i) { |batch| yield batch }
    end

    def in_batches(of: 1000, &block)
      return enum_for(:in_batches, of:) unless block

      find_in_batches(batch_size: of, &block)
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def to_a
      @loaded ||= load_rows
    end
    alias to_ary to_a
    alias all to_a
    alias load to_a

    def size = to_a.size
    alias length size
    def count(*args, &block)
      return to_a.count(*args, &block) if args.any? || block
      return to_a.size if @static_rows

      @loaded = nil
      to_a.size
    end
    def empty? = to_a.empty?
    def any?(*args, &block) = to_a.any?(*args, &block)
    def exists?(conditions = nil)
      return any? if conditions.nil?

      where(conditions).any?
    end
    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def [](index) = to_a[index]
    def pluck(*columns) = to_a.map { |u| columns.size == 1 ? u.public_send(columns.first) : columns.map { |c| u.public_send(c) } }
    def pick(*columns) = pluck(*columns).first
    def ids = pluck(:id)
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect
    def index_by(&block) = to_a.index_by(&block)
    def delete_all
      ids = self.ids
      return 0 if ids.empty?

      User.write { |db| UserQueries::DeleteMany.call(db, ids: ids) }
    end
    def update_all(attributes)
      to_a.each { |u| u.update(attributes) }
    end
    def async_count
      count
    end
    def distinct = self
    def current_scope = nil
    def unscoped = self
    def dup_collection
      self.class.new(parts: @parts, binds: @binds, order: @order, limit: @limit_value, offset: @offset_value)
    end

    protected

    attr_reader :parts, :binds

    private

    def apply_conditions(conditions)
      return unless conditions.is_a?(Hash)

      conditions.each do |key, value|
        case key.to_sym
        when :id
          if value.is_a?(Array)
            raise NotImplementedError, 'subquery id filter' if value.any? { |v| v.respond_to?(:to_sql) }
            ids = value.map { |v| ActiveModel::Type::Integer.new(limit: 8).cast(v) }.compact
            if ids.empty?
              parts << :id_null
            else
              parts << :ids
              binds[:ids] = ids
            end
          elsif value.nil?
            parts << :id_null
          else
            cast = ActiveModel::Type::Integer.new(limit: 8).cast(value)
            if cast.nil?
              parts << :id_null
            else
              parts << :id
              binds[:id] = cast
            end
          end
        when :email
          parts << :email
          binds[:email] = value.to_s
        when :account_id
          if value.is_a?(Array)
            parts << :account_ids
            binds[:account_ids] = value.map(&:to_i)
          else
            parts << :account_id
            binds[:account_id] = value.to_i
          end
        when :role_id
          if value.is_a?(Array)
            parts << :role_ids
            binds[:role_ids] = value.map(&:to_i)
          else
            parts << :role_ids
            binds[:role_ids] = [value.to_i]
          end
        when :approved
          parts << (value ? :approved : :pending)
          binds[:approved] = true if value
        when :disabled
          parts << (value ? :disabled : :enabled)
        when :confirmed_at
          parts << (value.nil? ? :unconfirmed : :confirmed)
        when :confirmation_sent_at
          apply_confirmation_sent_at_filter(value)
        when :confirmation_token, :reset_password_token
          parts << key.to_sym
          binds[key.to_sym] = value
        when :unconfirmed_email
          parts << :unconfirmed_email
          binds[:unconfirmed_email] = value.to_s
        when :current_sign_in_at
          apply_time_range(key, value, 'current_sign_in')
        when :created_at
          apply_time_range(key, value, 'created_at')
        when :invite_id
          parts << :ids if value.nil?
          raise NotImplementedError, 'invite_id filter is not supported' unless value.nil?
        else
          raise NotImplementedError, "unsupported User filter #{key}"
        end
      end
    end

    def apply_confirmation_sent_at_filter(value)
      if value.nil?
        parts << :confirmation_sent_null
      elsif value.is_a?(Range)
        if value.begin
          parts << :confirmation_sent_at_from
          binds[:confirmation_from] = User.type_for_attribute(:confirmation_sent_at).cast(value.begin)
        end
        if value.end
          parts << (value.exclude_end? ? :confirmation_sent_at_before : :confirmation_sent_at_through)
          binds[:confirmation_before] = User.type_for_attribute(:confirmation_sent_at).cast(value.end)
        end
      else
        parts << :confirmation_sent_at_eq
        binds[:confirmation_sent_at] = User.type_for_attribute(:confirmation_sent_at).cast(value)
      end
    end

    def apply_time_range(_key, value, prefix)
      if value.is_a?(Range)
        if value.begin
          parts << :"#{prefix}_gte"
          binds[:after_time] = value.begin.is_a?(Date) ? value.begin.in_time_zone : value.begin
        end
        if value.end
          parts << :"#{prefix}_#{value.exclude_end? ? 'lt' : 'lte'}"
          binds[:before_time] = value.end.is_a?(Date) ? value.end.in_time_zone : value.end
        end
      elsif value.nil?
        parts << :"#{prefix}_lt"
        binds[:before_time] = Time.at(0)
      else
        parts << :"#{prefix}_gte"
        binds[:after_time] = value
      end
    end

    def apply_negated_conditions(conditions)
      return unless conditions.is_a?(Hash)

      conditions.each do |key, value|
        case key.to_sym
        when :confirmed_at
          parts << (value.nil? ? :confirmed : :unconfirmed)
        when :id
          parts << :except_ids
          binds[:except_ids] = Array(value).map(&:to_i)
        else
          raise NotImplementedError, "unsupported negated User filter #{key}"
        end
      end
    end

    def load_rows
      return [] if @parts.include?(:ids) && binds[:ids].empty?
      return [] if @parts.include?(:account_ids) && binds[:account_ids].empty?

      parts = @parts.uniq
      rows = User.read { |db| UserQueries::Collection.variant(*parts).call(db, **binds) }
      rows.map { |row| User.instantiate(row.user_attributes) }
    end
  end

  AssociationReflection = Struct.new(:name, :macro, :options, keyword_init: true) do
    def class_name = options[:class_name] || name.to_s.classify
    def klass = class_name.constantize
    def collection? = macro == :has_many
    def belongs_to? = macro == :belongs_to
    def has_one? = macro == :has_one
    def polymorphic? = !!options[:polymorphic]
    def through_reflection = nil
    def active_record? = true
    def active_record = options[:active_record] || User
    def foreign_key
      options[:foreign_key] || (macro == :belongs_to ? "#{name}_id" : "#{active_record.name.underscore}_id")
    end
    def primary_key_name = foreign_key
    def association_primary_key(_klass = nil) = options[:primary_key] || 'id'
    def active_record_primary_key = options[:primary_key] || 'id'
    def inverse_of = options[:inverse_of]
    def validate? = options.fetch(:validate, true)
    def autosave? = options[:autosave]
    def through_reflection? = false
  end

  class << self
    def i18n_scope = :activerecord
    def table_name = 'users'

    DEVISE_CONFIG_NAMES = %i(
      confirm_within allow_unconfirmed_access_for reconfirmable reset_password_within
      reset_password_keys confirmation_keys authentication_keys case_insensitive_keys
      strip_whitespace_keys send_email_changed_notification send_password_change_notification
      password_length email_regexp sign_in_after_reset_password sign_in_after_change_password
      pepper stretches request_keys params_authenticatable http_authenticatable
      skip_session_storage http_authentication_key otp_secret_length otp_allowed_drift
      otp_encrypted_attribute_options otp_secret_encryption_key otp_backup_code_length
      otp_number_of_backup_codes remember_for extend_remember_period rememberable_options
      expire_all_remember_me_on_sign_out timeout_in maximum_attempts lock_strategy
      unlock_strategy unlock_in unlock_keys last_attempt_warning
    ).freeze

    DEVISE_CONFIG_NAMES.each do |config_name|
      define_method(config_name) do
        return instance_variable_get(:"@#{config_name}") if instance_variable_defined?(:"@#{config_name}")

        if Devise.respond_to?(config_name)
          value = Devise.public_send(config_name)
          return value unless value.nil?
        end
        DEVISE_DEFAULTS[config_name]
      end

      define_method(:"#{config_name}=") do |value|
        instance_variable_set(:"@#{config_name}", value)
      end
    end

    # Mastodon passes these as options to `devise` in the stock model; keep
    # the same class-level defaults on the plain model.
    def otp_secret_length
      return @otp_secret_length if defined?(@otp_secret_length)

      @otp_secret_length = 32
    end

    def otp_secret_length=(value)
      @otp_secret_length = value
    end

    def otp_number_of_backup_codes
      return @otp_number_of_backup_codes if defined?(@otp_number_of_backup_codes)

      @otp_number_of_backup_codes = 10
    end

    def otp_number_of_backup_codes=(value)
      @otp_number_of_backup_codes = value
    end

    def omniauth_providers
      Devise.omniauth_configs.keys
    end

    def devise(*modules, **options)
      @devise_modules ||= []
      @devise_modules |= modules.map(&:to_sym)
      @devise_options ||= {}
      @devise_options.merge!(options)
      options.each do |key, value|
        writer = :"#{key}="
        public_send(writer, value) if respond_to?(writer)
      end
      self
    end

    def devise_modules
      @devise_modules ||= %i(
        two_factor_authenticatable two_factor_backupable registerable recoverable
        validatable confirmable omniauthable
      )
    end

    def devise_modules=(mods)
      @devise_modules = mods
    end

    def devise_options
      @devise_options ||= {}
    end

    class OrmAdapter
      def get!(key)
        User.find(Array(key).first)
      end

      def get(key)
        keys = Array(key)
        records = keys.map { |id| User.find_by(id: id) }
        keys.size == 1 ? records.first : records
      end

      def find_first(conditions)
        User.find_by(conditions.transform_keys(&:to_sym))
      end
    end

    def to_adapter
      @to_adapter ||= OrmAdapter.new
    end
    def primary_key = 'id'
    def column_names = COLUMN_NAMES
    def ignored_columns = IGNORED_COLUMNS

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, 'User')
    end

    def arel_table
      @arel_table ||= Arel::Table.new(:users)
    end

    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      attrs = attrs.transform_keys(&:to_s).except(*IGNORED_COLUMNS)
      record = allocate
      record.send(:init_from_row, attrs)
      record
    end

    def read(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def transaction(&block)
      Qsql.source.transaction(connection_owner: ApplicationRecord, &block)
    end

    # Serialize changes that combine account security state with dependent
    # rows (browser sessions or security keys). Always lock the user first.
    def with_account_security_lock(user_id)
      Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, transaction|
        raise Mastodon::Persistence::RecordNotFound unless UserQueries::LockForAccountSecurity.call(db, id: user_id)

        yield db, transaction
      end
    end

    def erase_inactive_signup_ips(before:)
      max_id = (2**63) - 1
      loop do
        ids = write do |db|
          batch = UserQueries::InactiveSignupIpBatch.call(db, cutoff: before, max_id:).map(&:id)
          if batch.any?
            UserQueries::EraseInactiveSignupIps.call(db, ids: batch, cutoff: before, erased_at: Time.current.floor(6))
          end
          batch
        end
        break if ids.empty?

        max_id = ids.last - 1
      end
    end

    PG_ERRORS = Account::PG_ERRORS

    def translate_errors
      yield
    rescue PG::Error => e
      target = PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
      raise unless target

      raise target, "#{e.class}: #{e.message}"
    end

    def find(*ids)
      expects_array = ids.first.is_a?(Array)
      ids = ids.first if expects_array
      return [] if expects_array && ids.empty?

      ids = ids.compact.uniq
      case ids.size
      when 0
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} without an ID"
      when 1
        result = find_one(ids.first)
        expects_array ? [result] : result
      else
        find_some(ids)
      end
    end

    def find_by(attributes)
      case attributes
      when Hash
        attrs = attributes.transform_keys(&:to_sym)
        if attrs.size == 1
          key, value = attrs.first
          case key
          when :id
            return nil if value.nil?

            return find_one(value)
          when :email
            return nil if value.nil?

            row = read { |db| UserQueries::FindByEmail.call(db, email: value.to_s.strip) }
            return row && instantiate(row.user_attributes)
          when :account_id
            return nil if value.nil?

            row = read { |db| UserQueries::FindByAccountId.call(db, account_id: value.to_i) }
            return row && instantiate(row.user_attributes)
          when :confirmation_token
            return nil if value.blank?

            row = read { |db| UserQueries::FindByConfirmationToken.call(db, confirmation_token: value.to_s) }
            return row && instantiate(row.user_attributes)
          when :reset_password_token
            return nil if value.blank?

            row = read { |db| UserQueries::FindByResetPasswordToken.call(db, reset_password_token: value.to_s) }
            return row && instantiate(row.user_attributes)
          end
        end
        where(attrs).first
      when String, Integer
        find_one(attributes)
      else
        nil
      end
    rescue Mastodon::Persistence::RecordNotFound
      nil
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find #{name}")
    end

    def where(conditions = nil)
      collection = Collection.new
      conditions.nil? ? collection : collection.where(conditions)
    end

    def none
      Collection.new(static_rows: [])
    end

    def all
      Collection.new
    end

    def order(ordering) = all.order(ordering)
    def pluck(*columns) = all.pluck(*columns)

    def recent
      Collection.new.recent
    end

    def pending
      Collection.new.pending
    end

    def approved
      Collection.new.approved
    end

    def enabled
      Collection.new.enabled
    end

    def disabled
      Collection.new.disabled
    end

    def confirmed
      Collection.new.confirmed
    end

    def unconfirmed
      Collection.new.unconfirmed
    end

    def signed_in_recently
      Collection.new.signed_in_recently
    end

    def not_signed_in_recently
      Collection.new.not_signed_in_recently
    end

    def active
      Collection.new.active
    end

    def account_available
      Collection.new.account_available
    end

    def matches_email(value)
      Collection.new.tap do |c|
        c.send(:parts) << :email_prefix
        c.send(:binds)[:email_prefix] = value.to_s
      end
    end

    def matches_ip(value)
      Collection.new.tap do |c|
        c.send(:parts) << :matches_ip
        c.send(:binds)[:cidr] = value.to_s
      end
    end

    def those_who_can(*any_of_privileges)
      matching_role_ids = UserRole.that_can(*any_of_privileges).map(&:id)
      return none if matching_role_ids.empty?

      where(role_id: matching_role_ids)
    end

    def normalize_value_for(name, value)
      case name.to_sym
      when :email
        value.is_a?(String) ? value.strip.downcase : value
      when :locale
        return value if value.blank?

        I18n.available_locales.exclude?(value.to_sym) ? nil : value
      when :time_zone
        return value if value.blank?

        ActiveSupport::TimeZone[value].nil? ? nil : value
      when :chosen_languages
        value.present? ? value.compact_blank.presence : value
      else
        value
      end
    end

    def nested_attributes_options
      @nested_attributes_options ||= { invite_request: { allow_destroy: false, update_only: false, reject_if: :all_blank } }
    end


    def reflect_on_association(name)
      @associations ||= {
        account: AssociationReflection.new(name: :account, macro: :belongs_to, options: { class_name: 'Account', inverse_of: :user, required: true, optional: false }),
        role: AssociationReflection.new(name: :role, macro: :belongs_to, options: { class_name: 'UserRole', optional: true }),
        invite: AssociationReflection.new(name: :invite, macro: :belongs_to, options: { class_name: 'Invite', inverse_of: :users, optional: true }),
        invites: AssociationReflection.new(name: :invites, macro: :has_many, options: { class_name: 'Invite', inverse_of: :user, dependent: nil }),
        login_activities: AssociationReflection.new(name: :login_activities, macro: :has_many, options: { class_name: 'LoginActivity' }),
        invite_request: AssociationReflection.new(name: :invite_request, macro: :has_one, options: { class_name: 'UserInviteRequest', inverse_of: :user, dependent: :destroy }),
      }
      @associations[name.to_sym]
    end

    def skip_mx_check?
      Rails.env.local?
    end

    def count
      read { |db| UserQueries::Count.call(db) }
    end

    def last
      where.recent.limit(1).first
    end

    def exists?(conditions = nil)
      return false if conditions == false

      conditions = { id: conditions } if conditions && !conditions.is_a?(Hash)
      where(conditions).limit(1).any?
    end

    def create(attributes = nil)
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = nil)
      record = new(attributes)
      record.save!
      record
    end

    def find_or_initialize_by(attributes)
      where(attributes).first || new(attributes)
    end

    def generate_otp_secret(length = otp_secret_length)
      ROTP::Base32.random(length)
    rescue StandardError
      ROTP::Base32.random_base32(length)
    end

    def skip_mx_check? = Rails.env.local?

    # Devise class API -------------------------------------------------------

    def params_authenticatable?(strategy)
      params_authenticatable.is_a?(Array) ? params_authenticatable.include?(strategy) : params_authenticatable
    end

    def http_authenticatable?(strategy)
      http_authenticatable.is_a?(Array) ? http_authenticatable.include?(strategy) : http_authenticatable
    end

    def find_for_authentication(tainted_conditions)
      find_first_by_auth_conditions(tainted_conditions)
    end

    def find_for_database_authentication(conditions)
      find_for_authentication(conditions)
    end

    def find_first_by_auth_conditions(tainted_conditions, opts = {})
      tainted_conditions.try(:permit!) if tainted_conditions.respond_to?(:permit!)
      raw = tainted_conditions.respond_to?(:to_h) ? tainted_conditions.to_h : (tainted_conditions || {})
      conditions = raw.transform_keys(&:to_sym)
      conditions = conditions.merge(opts.transform_keys(&:to_sym))
      conditions.transform_values! { |v| v.is_a?(String) ? v.strip : v }
      if conditions[:email].present?
        conditions[:email] = conditions[:email].downcase
      end
      return find_by(email: conditions[:email]) if conditions[:email].present? && conditions.keys == [:email]
      return find_by(id: conditions[:id]) if conditions[:id].present? && conditions.keys == [:id]
      return find_by(confirmation_token: conditions[:confirmation_token]) if conditions[:confirmation_token].present? && conditions.keys == [:confirmation_token]
      return find_by(reset_password_token: conditions[:reset_password_token]) if conditions[:reset_password_token].present? && conditions.keys == [:reset_password_token]

      where(conditions).first
    rescue NotImplementedError
      raise
    rescue StandardError
      nil
    end

    def serialize_into_session(record)
      [record.to_key, record.authenticatable_salt]
    end

    def serialize_from_session(key, salt)
      keys = Array(key)
      return nil unless keys.size == 1

      record = find_by(id: keys.first)
      record if record && record.authenticatable_salt.present? && Devise.secure_compare(record.authenticatable_salt.to_s, salt.to_s)
    end

    def serialize_into_cookie(record)
      [record.to_key, record.authenticatable_salt]
    end

    def serialize_from_cookie(key, salt)
      serialize_from_session(key, salt)
    end

    def serialize_from_id(id)
      id
    end

    def deserialize_from_id(id)
      find_by(id: id)
    end

    def with_reset_password_token(token)
      return nil if token.blank?

      reset_password_token = token_digest(:reset_password_token, token.to_s)
      find_by(reset_password_token: reset_password_token)
    end

    def token_digest(column, raw)
      return nil if raw.blank?

      Devise.token_generator.digest(self, column, raw)
    rescue StandardError
      Devise.token_generator.digest(self.class, column, raw)
    end

    def send_reset_password_instructions(attributes = {})
      user = find_or_initialize_with_errors(reset_password_keys, attributes, :not_found)
      user.send_reset_password_instructions if user.persisted?
      user
    end

    def reset_password_by_token(attributes = {})
      attributes.try(:permit!) if attributes.respond_to?(:permit!)
      attrs = attributes.respond_to?(:to_h) ? attributes.to_h.transform_keys(&:to_sym) : attributes.transform_keys(&:to_sym)
      original_token = attrs[:reset_password_token]
      reset_password_token = token_digest(:reset_password_token, original_token.to_s)
      user = find_or_initialize_with_error_by(:reset_password_token, reset_password_token)
      if user.persisted?
        if user.reset_password_period_valid?
          user.reset_password(attrs[:password], attrs[:password_confirmation], expected_token: reset_password_token)
        else
          user.errors.add(:reset_password_token, :expired)
        end
      end
      user.reset_password_token = original_token if user.reset_password_token.present?
      user
    end

    def send_confirmation_instructions(attributes = {})
      confirmable = find_by_unconfirmed_email_with_errors(attributes) if reconfirmable
      unless confirmable.try(:persisted?)
        confirmable = find_or_initialize_with_errors(confirmation_keys, attributes, :not_found)
      end
      confirmable.resend_confirmation_instructions if confirmable.persisted?
      confirmable
    end

    def confirm_by_token(confirmation_token)
      if confirmation_token.blank?
        confirmable = new
        confirmable.errors.add(:confirmation_token, :blank)
        return confirmable
      end

      confirmable = find_first_by_auth_conditions(confirmation_token: confirmation_token)
      unless confirmable
        confirmation_digest = token_digest(:confirmation_token, confirmation_token)
        confirmable = confirmation_digest && find_by(confirmation_token: confirmation_digest)
      end

      if confirmable
        confirmable.confirm if confirmable.persisted?
      else
        confirmable = new
        confirmable.errors.add(:confirmation_token, :invalid)
      end
      confirmable
    end

    def find_by_unconfirmed_email_with_errors(attributes = {})
      attributes.try(:permit!) if attributes.respond_to?(:permit!)
      raw = attributes.respond_to?(:to_h) ? attributes.to_h : (attributes || {})
      attrs = raw.transform_keys(&:to_sym)
      email = attrs[:email]
      existing = email.present? ? where(unconfirmed_email: email.to_s.strip.downcase).first : nil
      return existing if existing

      new(attrs.slice(*confirmation_keys)).tap do |record|
        confirmation_keys.each { |key| record.errors.add(key, attrs[key].blank? ? :blank : :not_found) }
      end
    end

    def find_or_initialize_with_error_by(attribute, value, error = :invalid)
      find_or_initialize_with_errors([attribute], { attribute => value }, error)
    end

    def find_or_initialize_with_errors(required_attributes, attributes, error = :invalid)
      attributes.try(:permit!) if attributes.respond_to?(:permit!)
      raw = attributes.respond_to?(:to_h) ? attributes.to_h : (attributes || {})
      attrs = raw.transform_keys(&:to_sym)
      required = required_attributes.map(&:to_sym)
      found_attrs = attrs.slice(*required)
      found_attrs = found_attrs.delete_if { |_k, v| v.blank? }
      if found_attrs.size == required.size
        record = find_first_by_auth_conditions(found_attrs)
        return record if record
      end
      new(attrs.slice(*required)).tap do |record|
        required.each do |key|
          record.errors.add(key, found_attrs[key].blank? ? :blank : error)
        end
      end
    end

    def new_with_session(params, _session)
      attributes = params.to_h.stringify_keys
      keys = %w(date_of_birth(1i) date_of_birth(2i) date_of_birth(3i))
      if keys.intersect?(attributes.keys)
        parts = keys.map { |key| attributes.delete(key) }
        attributes['date_of_birth'] = parse_birth_date(parts)
      end
      new(attributes)
    end

    def parse_birth_date(parts)
      return if parts.all?(&:blank?)

      Date.new(*parts.map { |part| Integer(part.to_s, 10) })
    rescue ArgumentError
      issue = ActiveModel::Error.new(nil, :date_of_birth, :invalid)
      raise Mastodon::Persistence::MultiparameterAssignmentErrors.new([issue])
    end
    private :parse_birth_date

    private

    def find_one(id)
      cast_id = ActiveModel::Type::Integer.new(limit: 8).cast(id)
      row = cast_id ? read { |db| UserQueries::Find.call(db, id: cast_id) } : nil
      return instantiate(row.user_attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} with 'id'=#{id.inspect}"
    end

    def find_some(ids)
      cast_ids = ids.map { |id| ActiveModel::Type::Integer.new(limit: 8).cast(id) }.compact
      rows = cast_ids.empty? ? [] : read { |db| UserQueries::FindMany.call(db, ids: cast_ids) }
      return rows.map { |row| instantiate(row.user_attributes) } if rows.size == ids.size

      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find all #{name.pluralize} with 'id': (#{ids.map(&:inspect).join(', ')}) (found #{rows.size} results, but was looking for #{ids.size})."
    end
  end

  # ---------------------------------------------------------------------------
  # Construction / persistence / dirty tracking
  # ---------------------------------------------------------------------------

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @preloaded = {}
    super()
    @original_attributes = current_attributes
    assign_attributes(attributes) if attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    @preloaded = {}
    attributes.each do |key, value|
      next unless COLUMN_NAMES.include?(key)

      # Database rows already hold ciphertext for otp_secret.
      @attributes.write_from_user(key, value)
    end
    @original_attributes = current_attributes
    @saved_changes = {}
    @settings = nil
    self
  end
  private :init_from_row

  def [](attribute)
    value = raw_attribute(attribute)
    attribute.to_s == 'otp_secret' && value ? Keypair.encryption_type.deserialize(value) : value
  end

  def []=(attribute, value)
    value = Keypair.encryption_type.serialize(value) if attribute.to_s == 'otp_secret' && !value.nil?
    @attributes.write_from_user(attribute.to_s, value)
  end

  def raw_attribute(name)
    @attributes.fetch_value(name.to_s)
  end
  private :raw_attribute

  def has_attribute?(name)
    COLUMN_NAMES.include?(name.to_s) || %w(external bypass_registration_checks date_of_birth agreement website confirm_password).include?(name.to_s)
  end

  def attributes
    COLUMN_NAMES.index_with { |name| raw_attribute(name) }
  end

  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def attributes_before_type_cast
    COLUMN_NAMES.index_with do |name|
      attribute = @attributes[name.to_s] if @attributes.respond_to?(:[])
      attribute.respond_to?(:value_before_type_cast) ? attribute.value_before_type_cast : send(name)
    end
  end

  def attributes_for_database
    attrs = {}
    COLUMN_NAMES.each do |column|
      attrs[column.to_sym] = raw_attribute(column)
    end
    attrs
  end

  def current_attributes
    COLUMN_NAMES.index_with { |name| raw_attribute(name) }
  end

  def changes
    baseline = @original_attributes || {}
    current_attributes.each_with_object({}) do |(name, value), out|
      next if baseline[name] == value

      out[name] = [baseline[name], value]
    end
  end

  def changed? = changes.any?
  alias has_changes_to_save? changed?
  alias dirty? changed?
  def changed_attribute_names_to_save = changes.keys.map(&:to_sym)

  def changes_applied
    diff = changes
    @original_attributes = current_attributes
    @saved_changes = diff
  end

  def saved_changes = @saved_changes || {}
  def previous_changes = saved_changes
  def saved_change_to_attribute?(name) = saved_changes.key?(name.to_s)
  def saved_change_to_attribute(name) = saved_changes[name.to_s]
  def attribute_before_last_save(name) = saved_changes.dig(name.to_s, 0)
  def clear_changes_information
    @original_attributes = current_attributes
    @saved_changes = {}
  end

  def saved_change_to_settings
    pair = saved_changes['settings']
    return nil unless pair

    [UserSettingsSerializer.load(pair[0]), UserSettingsSerializer.load(pair[1])]
  end

  COLUMN_NAMES.each do |column|
    next if method_defined?(:"#{column}?")

    define_method(:"#{column}?") do
      value = raw_attribute(column)
      value.respond_to?(:zero?) ? !value.zero? : value.present?
    end
  end

  COLUMN_NAMES.each do |column|
    define_method(:"will_save_change_to_#{column}?") { changes.key?(column) }
    define_method(:"saved_change_to_#{column}?") { saved_changes.key?(column) }
    define_method(:"#{column}_changed?") { changes.key?(column) }
    define_method(:"#{column}_before_last_save") { saved_changes.dig(column, 0) }
    define_method(:"#{column}_was") { (@original_attributes || {})[column] }
  end

  def to_key
    persisted? ? [id] : nil
  end

  def to_param
    id&.to_s
  end

  def ==(other)
    return true if equal?(other)

    other.instance_of?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [self.class, id].hash
  end

  def new_record? = @new_record
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false
  def association_cached?(name) = @preloaded[name.to_sym]&.loaded? || false
  def previously_new_record? = @previously_new_record || false
  alias persisted_new_record? previously_new_record?

  def approved? = !!self[:approved]
  def disabled? = !!self[:disabled]
  def external? = !!self[:external]
  def bypass_registration_checks? = !!self[:bypass_registration_checks]
  def otp_required_for_login? = !!self[:otp_required_for_login]
  def require_tos_interstitial? = !!self[:require_tos_interstitial]

  def association(name)
    @preloaded[name.to_sym] ||= PreloadedAssociation.new(name)
  end

  def preload_account(value)
    association(:account).target = value
  end

  def preload_role(value)
    association(:role).target = value
  end

  def preload_association(name, target)
    association(name).target = target
  end

  def overwrite_association(name, target)
    association(name).target = target
  end

  def reload
    row = self.class.read { |db| UserQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{self.class.name} with 'id'=#{id.inspect}" unless row

    init_from_row(row.user_attributes.to_h.transform_keys(&:to_s))
    errors.clear
    self
  end

  def save(**options)
    return false if @saving_record

    @saving_record = true
    validate = options[:validate] != false
    return false if validate && !valid_for_save?

    @new_record ? insert_record(validate:) : update_record
  ensure
    @saving_record = false
  end

  def saving_record? = !!@saving_record

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    assign_attributes(attributes)
    save!
  end

  def update_attribute(name, value)
    public_send(:"#{name}=", value)
    save(validate: false)
  end

  def update_column(name, value)
    update_columns(name => value)
  end

  def update_columns(attributes)
    return false unless persisted?

    columns = attributes.keys.map(&:to_s)
    raise ArgumentError, 'unsupported user column' unless (columns - (COLUMN_NAMES - %w(id created_at))).empty?
    return true if columns.empty?

    assign_attributes(attributes)
    return false unless persist_update(columns)

    @saved_changes = changes.slice(*columns)
    @original_attributes.merge!(current_attributes.slice(*columns))
    true
  end

  def increment(name, by = 1)
    public_send(:"#{name}=", public_send(name).to_i + by)
  end

  def increment!(name, by = 1)
    increment(name, by)
    save!
  end

  def decrement!(name, by = 1)
    public_send(:"#{name}=", public_send(name).to_i - by)
    save!
  end

  def touch(*)
    update!(updated_at: Time.current)
  end

  def transaction(&block)
    self.class.transaction(&block)
  end

  def destroy
    return false if @destroyed

    cleanup_dependents
    self.class.write { |db| UserQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end

  def destroy!
    destroy
  end

  def cleanup_dependents
    LoginActivity.delete_for_user(id)
    WebauthnCredential.remove_all_for_user(id)
    revoke_sessions!
    UserInviteRequest.delete_for_user(id)
  rescue StandardError => e
    Rails.logger.warn("user dependent cleanup failed: #{e.class}: #{e.message}")
  end

  # ---------------------------------------------------------------------------
  # Validations
  # ---------------------------------------------------------------------------

  validates :email, presence: true, email_address: true, length: { maximum: 320 }
  validates :email, format: { with: ->(user) { user.class.email_regexp } }, allow_blank: true, if: :will_save_change_to_email?
  validate :validate_email_uniqueness
  validate :validate_password
  validates :email, email_mx: { attempt_ip: :sign_up_ip }, if: :validate_email_dns?
  validates_with UserEmailValidator, if: -> { (ENV['EMAIL_DOMAIN_LISTS_APPLY_AFTER_CONFIRMATION'] == 'true' || !confirmed?) && will_save_change_to_email? }
  validates :agreement, acceptance: { allow_nil: false, accept: [true, 'true', '1'] }, on: :create
  validates_with RegistrationFormTimeValidator, on: :create
  validates :website, absence: true, on: :create
  validates :confirm_password, absence: true, on: :create
  validates :date_of_birth, presence: true, date_of_birth: true, on: :create, if: -> { Setting.min_age.present? && !bypass_registration_checks? }
  validate :validate_role_elevation
  validate :validate_account
  validate :validate_registration_reason
  validate :validate_password_confirmation

  def validate_email_uniqueness
    return if email.blank?

    existing = self.class.find_by(email: email.to_s.strip)
    return if existing.nil?
    return if persisted? && existing.id == id

    errors.add(:email, :taken)
  end

  def validate_password_confirmation
    return if password_confirmation.nil?

    errors.add(:password_confirmation, :confirmation, attribute: self.class.human_attribute_name(:password)) if password != password_confirmation
  end

  def validate_password
    return unless password_required?

    if new_record? && password.blank? && !@password_digest_set
      errors.add(:password, :blank)
      return
    end
    return if password.blank?

    length = Devise.password_length
    errors.add(:password, :too_short, count: length.begin) if length.begin && password.length < length.begin
    errors.add(:password, :too_long, count: length.end) if length.end && password.length > length.end
  end

  def validate_registration_reason
    return unless new_record?

    if @registration_reason&.text.blank?
      errors.add(:invite_request, :blank) if invite_text_required?
    elsif !@registration_reason.valid?
      @registration_reason.errors.each { |error| errors.import(error, attribute: :"invite_request.#{error.attribute}") }
    end
  end

  def validate_role_elevation
    errors.add(:role_id, :elevated) if defined?(@current_account) && role&.overrides?(@current_account&.user_role)
  end

  def validate_account
    record = account
    if record.nil?
      errors.add(:account, :blank, message: :required)
    elsif (record.new_record? || @pending_account_attributes.present?) && !record.valid?(record.new_record? ? :create : :update)
      record.errors.each { |error| errors.import(error, attribute: :"account.#{error.attribute}") }
    end
  end

  def validate_email_dns?
    email_changed? && !external? && !self.class.skip_mx_check?
  end

  def invite_text_required?
    Setting.require_invite_text && !open_registrations? && !invite&.bypass_approval? && !external? && !bypass_registration_checks?
  end

  # ---------------------------------------------------------------------------
  # Lifecycle
  # ---------------------------------------------------------------------------

  def valid?(context = nil)
    prepare_for_validation unless @preparing_for_validation
    super(context || (new_record? ? :create : :update))
  end

  def valid_for_save?
    valid?(new_record? ? :create : :update)
  end

  def prepare_for_validation
    return if @preparing_for_validation

    @preparing_for_validation = true
    begin
      prepare_for_validation_fields
    ensure
      @preparing_for_validation = false
    end
  end

  def prepare_for_validation_fields
    if email.present?
      self.email = email.strip.downcase
    end
    if locale.present? && I18n.available_locales.exclude?(locale.to_sym)
      self.locale = nil
    end
    if time_zone.present? && ActiveSupport::TimeZone[time_zone].nil?
      self.time_zone = nil
    end
    self.chosen_languages = chosen_languages.compact_blank.presence if chosen_languages.present?
    sanitize_role
    if password.present? && password_required? && !@password_digest_set
      self.encrypted_password = password_digest(password)
      @password_digest_set = true
    end
    prepare_settings_dump
  end

  def prepare_settings_dump
    return unless @settings

    dump = UserSettingsSerializer.dump(@settings)
    self[:settings] = dump if self[:settings] != dump
  end

  def sanitize_role
    self.role_id = nil if role_id == UserRole::EVERYONE_ROLE_ID
  end

  def insert_record(validate: true)
    self.created_at ||= Time.current.floor(6)
    self.updated_at ||= Time.current.floor(6)

    if @registration_reason&.text.present?
      # A registration reason, new account and user must be committed together.
      row, request = Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db|
        new_user = insert_user_row(validate:)
        raise Mastodon::Persistence::Rollback unless new_user

        reason = UserInviteRequest.record_for_registration!(db, user_id: new_user.id, text: @registration_reason.text)
        [new_user, reason]
      end
    else
      row = insert_user_row(validate:)
    end
    return false unless row

    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self.invite_request = request if @registration_reason
    @registration_reason = nil
    @new_record = false
    @destroyed = false
    @previously_new_record = true
    changes_applied
    run_after_create
    run_after_commit(:create)
    true
  end

  def insert_user_row(validate:)
    run_before_create
    prepare_for_validation if password.present? && password_required?
    return if validate && !valid?(:create)

    binds = attributes_for_database
    self.class.write do |db|
      if id.present?
        UserQueries::InsertWithId.call(db, **binds)
      else
        UserQueries::Insert.call(db, **binds.except(:id))
      end
    end
  end

  def update_record
    clear_reset_token = will_save_change_to_encrypted_password? || will_save_change_to_email?
    prepare_update_security_fields
    if !changed? && !clear_reset_token
      run_after_commit(:update)
      return true
    end

    self.updated_at = Time.current.floor(6) unless will_save_change_to_updated_at?
    changed = changes.keys - %w(id created_at)
    changed |= %w(reset_password_token reset_password_sent_at) if clear_reset_token
    row = persist_update(changed)
    unless row
      errors.add(@expected_reset_token ? :reset_password_token : :base, :invalid)
      return false
    end

    self.updated_at = row.updated_at
    @previously_new_record = false
    changes_applied
    run_after_update
    run_after_commit(:update)
    true
  end

  def persist_update(columns)
    raise ArgumentError, 'cannot change the ID of a persisted user' if will_save_change_to_id?

    binds = attributes_for_database.except(:created_at)
    binds[:updated_at] = updated_at&.floor(6)
    self.class.write do |db|
      UserQueries::UpdateAll.call(db, **binds, changed: columns, expected_reset_token: @expected_reset_token)
    end
  end
  private :persist_update

  def prepare_update_security_fields
    if changes.key?('encrypted_password') || changes.key?('email')
      self.reset_password_token = nil unless reset_password_token.nil?
      self.reset_password_sent_at = nil unless reset_password_sent_at.nil?
    end

    @reconfirmation_required = false
    if self.class.reconfirmable && will_save_change_to_email? && !@bypass_confirmation_postpone && email.present? && persisted?
      @reconfirmation_required = true
      old_email = email_was
      self.unconfirmed_email = email
      self[:email] = old_email
      self.confirmation_token = nil
      generate_confirmation_token
    end
    @bypass_confirmation_postpone = false
  end

  def run_before_create
    set_approved
    set_age_verified_at
    materialize_nested_attributes
    persist_account_association
    generate_confirmation_token if !confirmed? && !@skip_confirmation_notification
  end

  def persist_account_association
    loaded, record = preloaded_value(:account)
    return unless loaded && record

    unless record.persisted?
      unless record.save
        record.errors.each do |err|
          errors.add(:"account.#{err.attribute}", err.type, **err.options)
        end
        raise Mastodon::Persistence::RecordInvalid, record
      end
    end

    self.account_id = record.id
  end

  def materialize_nested_attributes
    return unless @pending_account_attributes

    attrs = @pending_account_attributes
    @pending_account_attributes = nil
    account_record = account
    if account_record.nil?
      account_record = Account.new(attrs)
      association(:account).target = account_record
    elsif account_record.persisted? && attrs.any?
      account_record.assign_attributes(attrs)
    end
    unless account_record.save
      account_record.errors.each do |err|
        errors.add(:"account.#{err.attribute}", err.type, **err.options)
      end
      raise Mastodon::Persistence::RecordInvalid, account_record
    end
    self.account = account_record
  end

  def run_after_create
    increment_invite_uses
    trigger_webhooks
    if saved_change_to_settings
      reload_home_feed
    end
    send_pending_devise_notifications
    send_on_create_confirmation_instructions if confirmation_required? && !@skip_confirmation_notification && email.present?
  end

  def run_after_update
    if saved_change_to_encrypted_password? && !@skip_password_change_notification && self.class.send_password_change_notification
      send_devise_notification(:password_change)
    end
    if @reconfirmation_required && (email.present? || unconfirmed_email.present?)
      send_reconfirmation_instructions
      if self.class.send_email_changed_notification
        old_email = email
        send_devise_notification(:email_changed, to: old_email)
      end
    elsif saved_change_to_email? && !@skip_email_changed_notification && self.class.send_email_changed_notification
      send_devise_notification(:email_changed, to: email_before_last_save)
    end
    reload_home_feed if saved_change_to_settings
  end

  def run_after_commit(action)
    send_pending_devise_notifications
  end

  def set_approved
    self.approved = if requires_approval?
                      false
                    else
                      open_registrations? || valid_bypassing_invitation? || external?
                    end
    self.disabled ||= !approved && Setting.postpone_confirmation_emails
  end

  def set_age_verified_at
    self.age_verified_at = Time.now.utc if Setting.min_age.present? && age_verified_at.nil?
  end

  # ---------------------------------------------------------------------------
  # Associations
  # ---------------------------------------------------------------------------

  def preloaded_value(name)
    assoc = @preloaded[name.to_sym]
    return [true, assoc.target] if assoc&.loaded?

    [false, nil]
  end

  def account
    loaded, value = preloaded_value(:account)
    return value if loaded

    live = account_id ? Account.find_by(id: account_id) : nil
    association(:account).target = live if account_id
    live
  end

  def build_account(attributes = {})
    account_record = Account.new(attributes)
    self.account = account_record
    account_record
  end

  def account=(value)
    association(:account).target = value
    value.association(:user).target = self if value.respond_to?(:association)
    self[:account_id] = value&.id
  end

  def account_attributes=(attributes)
    attrs = attributes.to_h.transform_keys(&:to_s)
    @pending_account_attributes = attrs
    if account
      account.assign_attributes(attrs)
    else
      self.account = Account.new(attrs)
    end
  end

  def settings
    @settings ||= UserSettingsSerializer.load(self[:settings])
  end

  def settings=(value)
    @settings = value.is_a?(UserSettings) ? value : UserSettings.new(value)
    self[:settings] = UserSettingsSerializer.dump(@settings)
  end

  def invite
    loaded, value = preloaded_value(:invite)
    return value if loaded

    invite_id ? Invite.find_by(id: invite_id) : nil
  end

  def invite=(value)
    self.invite_id = value&.id
    association(:invite).target = value
  end

  def created_by_application
    loaded, value = preloaded_value(:created_by_application)
    return value if loaded && value&.id == created_by_application_id

    created_by_application_id ? Doorkeeper::Application.find_by(id: created_by_application_id) : nil
  end

  def created_by_application=(value)
    self.created_by_application_id = value&.id
    association(:created_by_application).target = value
  end

  def role
    loaded, value = preloaded_value(:role)
    return value if loaded

    if role_id.nil?
      UserRole.everyone
    else
      UserRole.find_by(id: role_id)
    end
  end

  def role_id=(value)
    previous_id = role_id
    self[:role_id] = value
    @preloaded.delete(:role) if previous_id != role_id
  end

  def role=(value)
    self.role_id = value&.id
    association(:role).target = value if value
  end

  def preloaded_role
    association(:role).target
  end

  def can?(*args, &block) = role&.can?(*args, &block)

  def applications
    Doorkeeper::Application.where(owner_id: id, owner_type: 'User')
  end

  def backups
    Backup.where(user_id: id)
  end

  def invites
    Invite.where(user_id: id)
  end

  def login_activities
    LoginActivity::OutcomeCounts.new(user_id: id, success: :any)
  end

  def webauthn_credentials
    WebauthnCredential::Collection.new(persisted? ? id : nil)
  end

  def registered_security_keys
    loaded, value = preloaded_value(:webauthn_credentials)
    loaded ? value : WebauthnCredential.for_user(persisted? ? id : nil)
  end

  def ips
    loaded, value = preloaded_value(:ips)
    loaded ? value : UserIp.for_user(id)
  end

  def recent_ips
    UserIp.recent_for_user(id)
  end

  def invite_request
    loaded, value = preloaded_value(:invite_request)
    return value if loaded

    UserInviteRequest.for_user(id)
  end

  def build_invite_request(attributes = {})
    self.invite_request = UserInviteRequest.new(attributes)
  end

  def invite_request=(value)
    @registration_reason = value if new_record?
    association(:invite_request).target = value
    value.user = self if value
  end

  def invite_request_attributes=(attributes)
    build_invite_request(text: attributes.to_h.with_indifferent_access[:text])
  end

  def session_activations
    @session_activations = SessionActivation.recent_for_user(id)
  end

  # ---------------------------------------------------------------------------
  # Behaviour preserved from the ActiveRecord model
  # ---------------------------------------------------------------------------

  def invited? = invite_id.present?
  def valid_invitation? = invite_id.present? && invite&.valid_for_use?
  def valid_bypassing_invitation? = valid_invitation? && invite&.bypass_approval?

  def disable!
    update!(disabled: true)
    redis.publish("timeline:system:#{account.id}", { event: :kill }.to_json)
  end

  def mails_disabled?
    disabled? && confirmed_at.nil? && confirmation_sent_at.nil?
  end

  def enable!
    update!(disabled: false)
    send_confirmation_instructions if confirmation_sent_at.nil? && confirmed_at.nil?
  end

  def to_log_human_identifier = account&.acct
  def to_log_route_param = account_id

  def mark_email_as_confirmed!
    wrap_email_confirmation do
      skip_confirmation!
      save!
    end
  end

  def email_domain
    Mail::Address.new(email).domain
  rescue Mail::Field::ParseError
    nil
  end

  def update_sign_in!(new_sign_in: false)
    new_current = Time.now.utc
    self.last_sign_in_at = current_sign_in_at || new_current
    self.current_sign_in_at = new_current
    increment(:sign_in_count) if new_sign_in
    unless new_record?
      save(validate: false)
      prepare_returning_user!
    end
  end

  def pending? = !approved?
  def active_for_authentication? = account.present? && !account.memorial?

  def nonfunctional_reason
    if !confirmed?
      :pending_confirmation
    elsif !approved?
      :pending_approval
    elsif account.deleted?
      :account_deleted
    elsif account.suspended?
      :account_suspended
    elsif account.memorial?
      :memorial
    elsif disabled?
      :login_disabled
    elsif missing_2fa?
      :'2fa_required'
    end
  end

  def functional? = functional_or_moved? && account.moved_to_account_id.nil?
  def functional_or_moved? = !nonfunctional_reason
  def missing_2fa? = !two_factor_enabled? && role.require_2fa?
  def unconfirmed_or_pending? = unconfirmed? || pending?

  def approve!
    return if approved?

    enable! if disabled?
    update!(approved: true)
    reload unless confirmed?
    prepare_new_user! if confirmed?
  end

  def otp_enabled? = otp_required_for_login?

  # Store the ciphertext in the model snapshot and decrypt only for OTP use.
  # The same encryption type as Keypair keeps Rails' encrypted format and key rotation support.
  def otp_secret = self[:otp_secret]

  def otp_secret=(value)
    self[:otp_secret] = value
  end

  def current_otp
    ROTP::TOTP.new(otp_secret).now
  end

  def otp_provisioning_uri(account_name, otp_secret: self.otp_secret, issuer: 'Mastodon')
    ROTP::TOTP.new(otp_secret, issuer: issuer).provisioning_uri(account_name)
  end
  def webauthn_enabled?
    loaded, value = preloaded_value(:webauthn_credentials)
    loaded ? value.present? : WebauthnCredential.enabled_for?(persisted? ? id : nil)
  end

  def two_factor_enabled? = otp_required_for_login? || webauthn_enabled?

  def disable_otp_login!
    return unless otp_required_for_login?

    self.otp_required_for_login = false
    self.otp_secret = nil
    save!
  end

  def ensure_webauthn_id!
    return webauthn_id if webauthn_id

    with_refreshed_security_user do |user|
      user.update!(webauthn_id: WebAuthn.generate_user_id) unless user.webauthn_id
      user.webauthn_id
    end
  end

  def enroll_security_key(external_id:, public_key:, nickname:, sign_count:)
    result = with_refreshed_security_user do |user|
      key = WebauthnCredential.register_for_user(id, external_id:, public_key:, nickname:, sign_count:)
      next WebauthnCredential::Enrollment.new(credential: key, recovery_codes: nil, first_key: false) unless key.persisted?

      if user.otp_backup_codes.blank?
        codes = user.generate_otp_backup_codes!
        user.save!
      end
      first_key = WebauthnCredential.count_for_user(id) == 1
      WebauthnCredential::Enrollment.new(credential: key, recovery_codes: codes, first_key:)
    end
    @preloaded.delete(:webauthn_credentials) if result.credential.persisted?
    result
  end

  def remove_security_key(credential_id)
    result = with_refreshed_security_user do |user|
      key = WebauthnCredential.remove_owned(id, credential_id)
      next unless key

      event = if user.webauthn_enabled?
                :credential_deleted
              elsif user.otp_enabled?
                :webauthn_disabled
              else
                user.disable_two_factor!
                :two_factor_disabled
              end
      WebauthnCredential::Removal.new(credential: key, event:)
    end
    @preloaded.delete(:webauthn_credentials) if result
    result
  end

  def disable_two_factor!
    return persist_disabled_two_factor! if new_record?

    disabled = with_refreshed_security_user do |user|
      WebauthnCredential.remove_all_for_user(id)
      user.persist_disabled_two_factor!
      user
    end
    %w(otp_required_for_login otp_secret otp_backup_codes updated_at).each do |attribute|
      self[attribute] = @original_attributes[attribute] = disabled[attribute]
    end
    association(:webauthn_credentials).target = []
    true
  end

  def persist_disabled_two_factor!
    self.otp_required_for_login = false
    self.otp_secret = nil
    self.otp_backup_codes = [] if otp_backup_codes
    save!
  end
  protected :persist_disabled_two_factor!

  def with_refreshed_security_user
    self.class.with_account_security_lock(id) { yield self.class.find(id) }
  end
  private :with_refreshed_security_user

  def applications_last_used
    Doorkeeper::AccessToken.last_used_by_application(id)
  end

  def token_for_app(app)
    return nil if app.nil? || app.owner_type != 'User' || app.owner_id != id

    Doorkeeper::AccessToken.find_or_create_by(application_id: app.id, resource_owner_id: id) do |t|
      t.scopes = app.scopes
      t.expires_in = Doorkeeper.configuration.access_token_expires_in
      t.use_refresh_token = Doorkeeper.configuration.refresh_token_enabled?
    end
  end

  def activate_session(request)
    SessionActivation.activate(
      user_id: id,
      session_id: SecureRandom.hex,
      user_agent: request.user_agent,
      ip: request.remote_ip
    ).session_id
  end

  def clear_other_sessions(id)
    SessionActivation.revoke_other_sessions(self.id, id)
  end

  def revoke_sessions!
    SessionActivation.revoke_all_for_user(id)
    @session_activations&.clear
  end

  def web_push_subscription(session)
    return nil if session.nil?

    session.web_push_subscription
  end

  def invite_code=(code)
    self.invite = Invite.find_by(code: code) if code.present?
    @invite_code = code
  end

  def password=(new_password)
    @password = new_password
    if new_password.present?
      self.encrypted_password = password_digest(new_password)
      @password_digest_set = true
    end
  end

  def password_digest(raw)
    Devise::Encryptor.digest(self.class, raw)
  end

  def password_required?
    return false if external?

    new_record? || !password.nil? || !password_confirmation.nil?
  end

  def clean_up_passwords
    @password = nil
    self.password_confirmation = nil
    self.otp_attempt = nil
  end

  def update_with_password(params)
    attrs = params.respond_to?(:to_h) ? params.to_h.transform_keys(&:to_sym) : params.dup
    current_password = attrs.delete(:current_password)
    if attrs[:password].blank?
      attrs.delete(:password)
      attrs.delete(:password_confirmation) if attrs[:password_confirmation].blank?
    end
    result = if valid_password?(current_password)
               update(attrs)
             else
               assign_attributes(attrs)
               valid?
               errors.add(:current_password, current_password.blank? ? :blank : :invalid)
               false
             end
    clean_up_passwords
    result
  end

  def update_without_password(params)
    attrs = params.respond_to?(:to_h) ? params.to_h.transform_keys(&:to_sym) : params.dup
    attrs.delete(:password)
    attrs.delete(:password_confirmation)
    result = update(attrs)
    clean_up_passwords
    result
  end

  def destroy_with_password(current_password)
    if valid_password?(current_password)
      destroy
    else
      valid?
      errors.add(:current_password, current_password.blank? ? :blank : :invalid)
      false
    end
  end

  def skip_email_changed_notification!
    @skip_email_changed_notification = true
  end

  def skip_password_change_notification!
    @skip_password_change_notification = true
  end

  def after_database_authentication; end
  def valid_for_authentication? = block_given? ? yield : true
  def unauthenticated_message = :invalid
  def devise_modules = self.class.devise_modules

  def valid_password?(password)
    return false if encrypted_password.blank? || password.nil?

    Devise::Encryptor.compare(self.class, encrypted_password, password)
  rescue StandardError
    false
  end

  def authenticatable_salt
    encrypted_password && encrypted_password[0, 29]
  end

  def send_reset_password_instructions
    return false if encrypted_password.blank? && !external?

    raw, enc = Devise.token_generator.generate(self.class, :reset_password_token)
    self.reset_password_token = enc
    self.reset_password_sent_at = Time.now.utc
    save(validate: false)
    send_devise_notification(:reset_password_instructions, raw, {}) if errors.empty?
    raw
  end

  def reset_password_period_valid?
    reset_password_sent_at.present? && reset_password_sent_at >= (self.class.reset_password_within || 6.hours).ago
  end

  def reset_password(new_password, new_password_confirmation, expected_token: nil)
    return false if encrypted_password.blank? && !external?

    @expected_reset_token = expected_token

    if new_password.present?
      self.password = new_password
      self.password_confirmation = new_password_confirmation
      save
    else
      errors.add(:password, :blank)
      false
    end
  ensure
    @expected_reset_token = nil
  end

  def reset_password!
    # First, change password to something random, this revokes sessions and on-going access:
    change_password!(SecureRandom.hex)

    # Finally, send a reset password prompt to the user
    send_reset_password_instructions
  end

  def revoke_access!
    Doorkeeper::AccessGrant.by_resource_owner(self).touch_all(:revoked_at)
    Doorkeeper::AccessToken.by_resource_owner(self).in_batches do |batch|
      batch.touch_all(:revoked_at)
      Web::PushSubscription.where(access_token_id: batch.ids).delete_all
      payload = { event: :kill }.to_json
      redis.pipelined do |pipeline|
        batch.ids.each { |token_id| pipeline.publish("timeline:access_token:#{token_id}", payload) }
      end
    end
  end

  def change_password!(new_password)
    transaction do
      update!(password: new_password)
      revoke_sessions!
    end
    revoke_access!
  end

  # Confirmable ------------------------------------------------------------

  def confirmation_required? = !confirmed?

  def generate_confirmation_token
    return if mails_disabled?

    if confirmation_token && !confirmation_period_expired?
      @raw_confirmation_token = confirmation_token
    else
      self.confirmation_token = @raw_confirmation_token = Devise.friendly_token
      self.confirmation_sent_at = Time.now.utc
    end
    @raw_confirmation_token
  end

  def generate_confirmation_token!
    generate_confirmation_token && save(validate: false)
  end

  def send_confirmation_instructions
    return if mails_disabled?

    generate_confirmation_token! unless @raw_confirmation_token
    opts = pending_reconfirmation? ? { to: unconfirmed_email } : {}
    send_devise_notification(:confirmation_instructions, @raw_confirmation_token, opts)
    @raw_confirmation_token
  end

  def send_on_create_confirmation_instructions
    send_confirmation_instructions
  end

  def send_reconfirmation_instructions
    @reconfirmation_required = false
    send_confirmation_instructions unless @skip_confirmation_notification
  end

  def resend_confirmation_instructions
    if confirmed? && !pending_reconfirmation?
      errors.add(:email, :already_confirmed)
      return false
    end

    send_confirmation_instructions
  end

  def confirmation_period_valid?
    period = self.class.allow_unconfirmed_access_for
    return true if period.nil?
    return false if period.zero?

    confirmation_sent_at.present? && confirmation_sent_at.utc >= period.ago
  end

  def confirmation_period_expired?
    within = self.class.confirm_within
    within && confirmation_sent_at && Time.now.utc > confirmation_sent_at.utc + within
  end

  def pending_reconfirmation?
    self.class.reconfirmable && unconfirmed_email.present?
  end

  def skip_confirmation!
    self.confirmed_at = Time.now.utc
  end

  def skip_confirmation_notification!
    @skip_confirmation_notification = true
  end

  def skip_reconfirmation!
    @bypass_confirmation_postpone = true
    @skip_reconfirmation = true
  end

  def confirm(args = {})
    if confirmed? && !pending_reconfirmation?
      errors.add(:email, :already_confirmed)
      return false
    end
    if confirmation_period_expired?
      errors.add(:email, :confirmation_period_expired, period: Devise::TimeInflector.time_ago_in_words(self.class.confirm_within.ago))
      return false
    end

    wrap_email_confirmation do
      self.confirmed_at = Time.now.utc
      self.confirmation_token = nil
      self.confirmation_sent_at = nil
      saved = if pending_reconfirmation?
                skip_reconfirmation!
                self.email = unconfirmed_email
                self.unconfirmed_email = nil
                save(validate: true)
              else
                save(validate: args[:ensure_valid] == true)
              end
      saved
    end
  end

  def confirm!
    confirm
  end

  def inactive_message
    !confirmed? ? :unconfirmed : :inactive
  end

  # Recoverable/registerable helpers --------------------------------------

  def devise_mailer
    Devise.mailer
  end

  def send_devise_notification(notification, *args, **kwargs)
    kwargs = args.pop if args.last.is_a?(Hash) && kwargs.empty?
    transaction = self.class.current_transaction
    if transaction.respond_to?(:records) && Array(transaction.records).include?(self)
      pending_devise_notifications << [notification, args, kwargs]
    else
      render_and_send_devise_message(notification, *args, **kwargs)
    end
  end

  def send_pending_devise_notifications
    pending = pending_devise_notifications
    return if pending.empty?

    pending.slice!(0, pending.size).each do |notification, args, kwargs|
      render_and_send_devise_message(notification, *args, **kwargs)
    end
  end

  def login!(request = nil)
    update_sign_in!(new_sign_in: true)
  end

  # Two factor -------------------------------------------------------------

  def validate_and_consume_otp!(code, otp_secret: self.otp_secret)
    return false if !persisted? || code.blank? || otp_secret.blank?

    totp = ROTP::TOTP.new(otp_secret)
    drift = self.class.otp_allowed_drift
    after = consumed_timestep && consumed_timestep * totp.interval
    timestamp = totp.verify(code.to_s.gsub(/\s+/, ''), drift_behind: drift, drift_ahead: drift, after: after)
    return false unless timestamp

    timestep = timestamp / totp.interval
    row = self.class.write do |db|
      UserQueries::ConsumeOtp.call(
        db, id: id, consumed_timestep: timestep, updated_at: Time.current.floor(6),
        expected_updated_at: @original_attributes['updated_at'], expected_otp_secret: @original_attributes['otp_secret']
      )
    end
    return false unless row

    self.consumed_timestep = @original_attributes['consumed_timestep'] = timestep
    self.updated_at = @original_attributes['updated_at'] = row.updated_at
    true
  end

  def generate_otp_backup_codes!
    length = self.class.otp_backup_code_length.to_i
    count = self.class.otp_number_of_backup_codes.to_i
    codes = Array.new(count) { SecureRandom.hex(length) }
    self.otp_backup_codes = codes.map { |code| Devise::Encryptor.digest(self.class, code) }
    codes
  end

  def invalidate_otp_backup_code!(code)
    return false if code.blank?

    stored_codes = otp_backup_codes || []
    matched = stored_codes.find do |stored|
      Devise::Encryptor.compare(self.class, stored, code)
    rescue BCrypt::Errors::InvalidHash
      false
    end
    return false unless matched

    if new_record?
      self.otp_backup_codes = stored_codes - [matched]
      save!(validate: false)
    else
      return false unless persisted?

      row = self.class.write do |db|
        UserQueries::ConsumeOtpBackupCode.call(
          db, id: id, backup_code_hash: matched, updated_at: Time.current.floor(6),
          expected_updated_at: @original_attributes['updated_at']
        )
      end
      return false unless row

      self.otp_backup_codes = @original_attributes['otp_backup_codes'] = row.otp_backup_codes
      self.updated_at = @original_attributes['updated_at'] = row.updated_at
    end
    true
  end

  private

  def wrap_email_confirmation
    new_user = !confirmed?
    self.approved = true if grant_approval_on_confirmation?
    result = yield
    after_confirmation_tasks if new_user
    result
  end

  def after_confirmation_tasks
    reload unless approved?
    if approved?
      prepare_new_user!
    else
      notify_staff_about_pending_account!
    end
  end

  def prepare_new_user!
    BootstrapTimelineWorker.perform_async(account_id)
    ActivityTracker.increment('activity:accounts:local')
    ActivityTracker.record('activity:logins', id)
    UserMailer.welcome(self).deliver_later(wait: 1.hour)
    TriggerWebhookWorker.perform_async('account.approved', 'Account', account_id)
  end

  def prepare_returning_user!
    return unless confirmed?

    ActivityTracker.record('activity:logins', id)
    regenerate_feed! if inactive_since_duration?
  end

  def notify_staff_about_pending_account!
    User.those_who_can(:manage_users).includes(:account).find_each do |u|
      next unless u.allows_pending_account_emails?

      AdminMailer.with(recipient: u.account).new_pending_account(self).deliver_later
    end
  end

  def regenerate_feed!
    home_feed = HomeFeed.new(account)
    return if home_feed.regenerating?

    home_feed.regeneration_in_progress!
    RegenerationWorker.perform_async(account_id)
  end

  def grant_approval_on_confirmation?
    open_registrations? && !requires_approval?
  end

  def requires_approval?
    sign_up_from_ip_requires_approval? || sign_up_email_requires_approval? || sign_up_username_requires_approval?
  end

  def sign_up_from_ip_requires_approval?
    sign_up_ip.present? && IpBlock.severity_sign_up_requires_approval.containing(sign_up_ip.to_s).exists?
  end

  def sign_up_email_requires_approval?
    return false if email_domain.blank?

    records = []
    records = DomainResource.new(email_domain).mx unless self.class.skip_mx_check?
    EmailDomainBlock.requires_approval?(records + [email_domain], attempt_ip: sign_up_ip)
  end

  def sign_up_username_requires_approval?
    account&.username? && UsernameBlock.matches?(account.username, allow_with_approval: true)
  end

  def open_registrations?
    Setting.registrations_mode == 'open'
  end

  def trigger_webhooks
    TriggerWebhookWorker.perform_async('account.created', 'Account', account_id)
  end

  def reload_home_feed
    reblog_setting = initial_setting_display_own_boosts
    post_setting = initial_setting_display_own_posts
    MultiMergeIntoOwnHomeWorker.perform_async(account.id, post_setting, reblog_setting)
  end

  def initial_setting_display_own_boosts
    saved_change_to_settings.first['display_own_boosts']
  end

  def initial_setting_display_own_posts
    saved_change_to_settings.first['display_own_posts']
  end

  def increment_invite_uses
    invite&.increment!(:uses)
  end

  def pending_devise_notifications
    @pending_devise_notifications ||= []
  end

  def render_and_send_devise_message(notification, *args, **kwargs)
    devise_mailer.send(notification, self, *args, **kwargs).deliver_later
  end

  def send_password_change_notification
    send_devise_notification(:password_change)
  end

  def inactive_since_duration?
    last_sign_in_at.present? && last_sign_in_at < User::Activity::ACTIVE_DURATION.ago
  end
end
