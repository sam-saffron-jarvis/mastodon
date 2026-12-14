# frozen_string_literal: true

# == Schema Information
#
# Table name: web_settings
#
#  id         :bigint(8)        not null, primary key
#  data       :json
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  user_id    :bigint(8)        not null
#

# Plain ActiveModel replacement for the retired Web::Setting ActiveRecord
# model. All reads and writes go through Web::SettingQueries.
module Web
  class Setting
    include ActiveModel::Model
    include ActiveModel::Attributes
    include ActiveModel::Validations::Callbacks
    extend ActiveModel::Naming

    INSERT_LABEL = 'Web::SettingQueries::Insert'.freeze
    UPDATE_LABEL = 'Web::SettingQueries::Update'.freeze
    DELETE_LABEL = 'Web::SettingQueries::DeleteByUser'.freeze

    attribute :id, :integer, limit: 8
    attribute :user_id, :integer, limit: 8
    attribute :data, :string
    attribute :created_at, ActiveModel::Type::DateTime.new
    attribute :updated_at, ActiveModel::Type::DateTime.new

    validates :user_id, presence: true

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
        attributes = row.to_h
        attributes[:data] = row.data
        instantiate(attributes)
      end

      def find_by(user: nil, user_id: nil, **attributes)
        id = user ? user.id : (user_id || attributes[:user_id])
        return nil if id.nil?

        row = read { |db| Web::SettingQueries::FindByUser.call(db, user_id: id) }
        row ? from_row(row) : nil
      end

      def where(**attributes)
        Collection.new(attributes)
      end

      def read
        Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
      end

      def write(label)
        if Mastodon::QsqlRuntime.ar_free?
          Qsql.source.with(connection_owner: ApplicationRecord, allowed_writes: [label]) { |db| yield db }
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
        attrs = normalize(@attributes.merge(attributes.transform_keys(&:to_sym)))
        existing = Web::Setting.find_by(**attrs)
        existing || Web::Setting.new(attrs)
      end

      def first
        Web::Setting.find_by(**normalize(@attributes))
      end

      private

      def normalize(attrs)
        attrs = attrs.dup
        user = attrs.delete(:user)
        attrs[:user_id] = user.id if user && attrs[:user_id].nil?
        attrs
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

    attr_reader :user

    def user=(value)
      @user = value
      self.user_id = value&.id
    end

    # JSON column value as Ruby data, matching Active Record's json type.
    def data
      raw = self[:data]
      raw.is_a?(String) ? JSON.parse(raw) : raw
    end

    def data=(value)
      self[:data] = value.nil? ? nil : ActiveSupport::JSON.encode(value)
    end

    def update(attributes = nil, **keywords)
      assign_attributes(merged_attributes(attributes, keywords))
      return false unless valid?

      save
    end

    def update!(attributes = nil, **keywords)
      assign_attributes(merged_attributes(attributes, keywords))
      save!
    end

    def save
      return false unless valid?

      save!
      true
    end

    def save!
      raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

      now = Time.now.utc
      row = if new_record?
              self.class.write(INSERT_LABEL) do |db|
                Web::SettingQueries::Insert.call(db, user_id:, data: self[:data], created_at: created_at || now, updated_at: now)
              end
            else
              self.class.write(UPDATE_LABEL) do |db|
                Web::SettingQueries::Update.call(db, id:, data: self[:data], updated_at: now)
              end
            end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
      self
    end

    def destroy
      return if new_record?

      self.class.write(DELETE_LABEL) { |db| Web::SettingQueries::DeleteByUser.call(db, user_id:) }
      @new_record = true
    end

    private

    def mark_persisted!
      @new_record = false
    end

    def merged_attributes(attributes, keywords)
      if attributes.nil?
        keywords
      elsif keywords.empty?
        attributes
      else
        attributes.to_h.merge(keywords)
      end
    end

    def write(label, &block)
      self.class.write(label, &block)
    end
  end
end
