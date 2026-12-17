# frozen_string_literal: true

module Filters
  class Category
    include ActiveModel::Model
    include ActiveModel::Attributes
    include ActiveModel::Serialization

    VALID_CONTEXTS = %w(home notifications public thread account).freeze
    EXPIRATION_DURATIONS = [30.minutes, 1.hour, 6.hours, 12.hours, 1.day, 1.week].freeze
    TITLE_LENGTH_LIMIT = 256
    ACTIONS = %w(warn blur hide).index_with { |action| FilterCache::ACTIONS.key(action) }.freeze

    attribute :id, :integer, limit: 8
    attribute :account_id, :integer, limit: 8
    attribute :title, :string, default: ''
    attribute :context, default: -> { [] }
    attribute :action, :string, default: 'warn'
    attribute :expires_at, :datetime
    attribute :created_at, :datetime
    attribute :updated_at, :datetime

    attr_reader :assigned_keywords
    attr_writer :keywords, :statuses

    validates :action, inclusion: { in: ACTIONS.keys }
    validate :validate_keywords
    validates :title, :context, presence: true
    validates :title, length: { maximum: TITLE_LENGTH_LIMIT }
    validate :validate_context

    def self.model_name
      @model_name ||= ActiveModel::Name.new(self, nil, 'CustomFilter')
    end

    def self.i18n_scope
      :activerecord
    end

    def context=(values)
      super(values&.filter_map { |value| value.to_s.strip.presence })
    end

    def action=(value)
      super(value.is_a?(Numeric) ? ACTIONS.key(value) || value : value)
    end

    def filter_action=(value)
      self.action = value
    end

    def remember_keywords
      @original_keywords = keywords.to_h { |keyword| [keyword.id, keyword.attributes] }
    end

    alias filter_action action
    alias phrase title
    alias phrase= title=

    def irreversible=(value)
      self.action = ActiveModel::Type::Boolean.new.cast(value) ? :hide : :warn
    end

    def irreversible?
      action == 'hide'
    end

    def expires_in=(interval)
      self.expires_at = interval.present? ? interval.to_i.seconds.from_now : nil
    end

    def expires_in
      return unless expires?

      EXPIRATION_DURATIONS.find { |interval| interval.from_now >= expires_at }
    end

    def expires?
      expires_at.present?
    end

    def expired?
      expires? && expires_at < Time.now.utc
    end

    def persisted?
      id.present?
    end

    def keywords
      @keywords ||= []
    end

    def statuses
      @statuses ||= []
    end

    # Cocoon asks for reflection first, then calls this builder for its template.
    def self.reflect_on_association(_name)
      nil
    end

    def build_keyword
      Keyword.new
    end

    def keywords_attributes=(attributes)
      collection = if attributes.is_a?(Hash)
                     attributes.key?('id') || attributes.key?(:id) ? [attributes] : attributes.values
                   else
                     attributes
                   end
      # A stock nested assignment on an unloaded association adds existing
      # targets and new records in request order. Keep that order for autosave
      # without changing the order of the full collection in the response.
      @assigned_keywords = collection.filter_map { |attrs| assign_keyword(attrs.with_indifferent_access) }.uniq
    end

    private

    def assign_keyword(attributes)
      id = attributes[:id].presence
      destroy = ActiveModel::Type::Boolean.new.cast(attributes[:_destroy])
      values = attributes.except(:id, :_destroy)

      if id
        keyword = keywords.find { |item| item.id.to_s == id.to_s } || raise(Mastodon::Persistence::RecordNotFound)
        keyword.assign_attributes(values)
        keyword.mark_for_destruction if destroy
        keyword
      elsif !destroy && values.values.any?(&:present?)
        keyword = Keyword.new(values)
        keywords << keyword
        keyword
      end
    end

    def validate_context
      errors.add(:context, I18n.t('filters.errors.invalid_context')) if context.blank? || context.difference(VALID_CONTEXTS).any?
    end

    def validate_keywords
      (assigned_keywords || keywords).each do |keyword|
        next if keyword.marked_for_destruction? || @original_keywords&.fetch(keyword.id, nil) == keyword.attributes || keyword.valid?

        keyword.errors.each { |error| errors.import(error, attribute: :"keywords.#{error.attribute}") }
      end
    end
  end
end
