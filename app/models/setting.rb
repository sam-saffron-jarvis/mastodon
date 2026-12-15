# frozen_string_literal: true

# == Schema Information
#
# Table name: settings
#
#  id         :bigint(8)        not null, primary key
#  value      :text
#  var        :string           not null
#  created_at :datetime
#  updated_at :datetime
#

# This file is derived from a fork of the `rails-settings-cached` gem available at
# https://github.com/mastodon/rails-settings-cached/tree/v0.6.6-aliases-true, with
# the original available at:
# https://github.com/huacnlee/rails-settings-cached/tree/0.x

# It is licensed as follows:

# Copyright (c) 2006 Alastair Walker
# Some additional features added 2009 by Georg Ledermann
#
# Permission is hereby granted, free of charge, to any person obtaining
# a copy of this software and associated documentation files (the
# "Software"), to deal in the Software without restriction, including
# without limitation the rights to use, copy, modify, merge, publish,
# distribute, sublicense, and/or sell copies of the Software, and to
# permit persons to whom the Software is furnished to do so, subject to
# the following conditions:
#
# The above copyright notice and this permission notice shall be
# included in all copies or substantial portions of the Software.

# Plain ActiveModel replacement for the retired Setting ActiveRecord model.
# Every read and write goes through SettingQueries and an explicit qsql lease.
class Setting
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Validations::Callbacks

  INSERT_LABEL = 'SettingQueries::Insert'.freeze
  UPDATE_LABEL = 'SettingQueries::Update'.freeze
  UPDATE_BY_VAR_LABEL = 'SettingQueries::UpdateByVar'.freeze
  DELETE_BY_VAR_LABEL = 'SettingQueries::DeleteByVar'.freeze

  attribute :id, :integer, limit: 8
  attribute :var, :string
  attribute :value, :string
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :var, presence: true

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      record = new(attributes)
      record.send(:mark_persisted!)
      record
    end

    def from_row(row)
      instantiate(row.to_h)
    end

    # get or set a variable with the variable as the called method
    def method_missing(method, *args)
      if method.end_with?('=')
        var_name = method.to_s.chomp('=')
        self[var_name] = args.first
      else
        self[method.to_s]
      end
    end

    def respond_to_missing?(_method, _include_private = false)
      true
    end

    def cache_prefix_by_startup
      @cache_prefix_by_startup ||= Digest::MD5.hexdigest(default_settings.to_s)
    end

    def cache_key(var_name)
      "rails_settings_cached/#{cache_prefix_by_startup}/#{var_name}"
    end

    def find_by(var: nil, **attributes)
      key = var.nil? ? attributes[:var] : var
      row = read { |db| SettingQueries::RecordByKey.call(db, var: key.to_s) }
      row ? from_row(row) : nil
    end

    # Explicit compatibility collection for stock callers/specs:
    #   Setting.where(var: key).first_or_initialize(var: key)
    #   Setting.where(var: key).update_all(value: ...)
    def where(**attributes)
      Collection.new(attributes)
    end

    def [](key, source: Qsql.source)
      Rails.cache.fetch(cache_key(key)) do
        if key.is_a?(String)
          # Attribute cache fills separately from the caller's qsql queries.
          row = Qsql::Rails.with_notification_name('sql.qsql.setting') do
            source.with(connection_owner: ApplicationRecord) { |db| SettingQueries::ByKey.call(db, key:) }
          end
          row ? decode_value(row.value) : default_settings[key]
        else
          db_val = find_by(var: key.to_s)
          db_val ? db_val.value : default_settings[key]
        end
      end
    end

    def decode_value(value)
      YAML.safe_load(value, permitted_classes: [ActiveSupport::HashWithIndifferentAccess, Symbol]) if value.present?
    end

    # set a setting value by [] notation
    def []=(var_name, value)
      key = var_name.to_s
      now = Time.now.utc
      encoded = value.to_yaml
      row = write([INSERT_LABEL, UPDATE_LABEL]) do |db|
        existing = SettingQueries::RecordByKey.call(db, var: key)
        if existing
          SettingQueries::Update.call(db, id: existing.id, value: encoded, updated_at: now)
        else
          SettingQueries::Insert.call(db, var: key, value: encoded, created_at: now, updated_at: now)
        end
      end
      Rails.cache.write(cache_key(key), decode_value(row.value))
      value
    end

    def default_settings
      return @default_settings if defined?(@default_settings)

      content = Rails.root.join('config', 'settings.yml').read
      hash = content.empty? ? {} : YAML.safe_load(ERB.new(content).result, aliases: true).to_hash
      @default_settings = (hash[Rails.env] || {}).freeze
    end

    def read
      Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
    end

    def write(label)
      if Mastodon::QsqlRuntime.ar_free?
        Qsql.source.with(connection_owner: ApplicationRecord, allowed_writes: Array(label)) { |db| yield db }
      else
        Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
      end
    end
  end

  class Collection
    def initialize(attributes)
      @attributes = attributes.transform_keys(&:to_sym)
    end

    def first_or_initialize(attributes = {})
      key = (@attributes[:var] || attributes[:var] || attributes['var']).to_s
      Setting.find_by(var: key) || Setting.new(@attributes.merge(attributes).transform_keys(&:to_sym).merge(var: key))
    end

    def first
      key = @attributes[:var]
      return nil if key.nil?

      Setting.find_by(var: key.to_s)
    end

    def update_all(attributes)
      key = @attributes[:var]
      raise ArgumentError, 'Setting.where.update_all requires var:' if key.nil?
      raise ArgumentError, 'Setting.where.update_all supports value: only' unless (attributes.keys - [:value]).empty?

      now = Time.now.utc
      # This is the raw column update, not Setting[key]=. Keep serialized
      # values serialized once and leave the existing cache snapshot intact.
      encoded = attributes[:value]&.to_s
      Setting.write(Setting::UPDATE_BY_VAR_LABEL) do |db|
        SettingQueries::UpdateByVar.call(db, var: key.to_s, value: encoded, updated_at: now)
      end
      true
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def value
    self.class.decode_value(self[:value])
  end

  def value=(new_value)
    self[:value] = new_value.to_yaml
  end

  def assign_attributes(new_attributes)
    super
  end

  def update(attributes)
    assign_attributes(attributes)
    return false unless valid?

    save
  end

  def update!(attributes)
    assign_attributes(attributes)
    validate!
    save!
  end

  def validate!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    true
  end

  def save
    return false unless valid?

    save!
    true
  end

  def save!
    validate!
    now = Time.now.utc
    row = if new_record?
            write(INSERT_LABEL) do |db|
              SettingQueries::Insert.call(db, var:, value: self[:value], created_at: created_at || now, updated_at: now)
            end
          else
            write(UPDATE_LABEL) do |db|
              SettingQueries::Update.call(db, id:, value: self[:value], updated_at: now)
            end
          end
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @new_record = false
    rewrite_cache
    self
  end

  def destroy
    return if new_record?

    Setting.write(DELETE_BY_VAR_LABEL) do |db|
      SettingQueries::DeleteByVar.call(db, var:)
    end
    expire_cache
    @new_record = true
  end

  def rewrite_cache
    Rails.cache.write(cache_key, value)
  end

  def expire_cache
    Rails.cache.delete(cache_key)
  end

  def cache_key
    self.class.cache_key(var)
  end

  def to_param
    var
  end

  private

  def mark_persisted!
    @new_record = false
  end

  def write(label, &block)
    self.class.write(label, &block)
  end
end
