# frozen_string_literal: true

module Filters
  class Keyword
    include ActiveModel::Model
    include ActiveModel::Attributes
    include ActiveModel::Serialization

    KEYWORD_LENGTH_LIMIT = 512

    attribute :id, :integer, limit: 8
    attribute :custom_filter_id, :integer, limit: 8
    attribute :keyword, :string, default: ''
    attribute :whole_word, :boolean, default: true
    attribute :created_at, :datetime
    attribute :updated_at, :datetime

    attr_accessor :custom_filter

    validates :keyword, presence: true, length: { maximum: KEYWORD_LENGTH_LIMIT }

    def self.model_name
      @model_name ||= ActiveModel::Name.new(self, nil, 'CustomFilterKeyword')
    end

    def self.i18n_scope
      :activerecord
    end

    alias phrase keyword
    alias phrase= keyword=

    def persisted?
      id.present?
    end

    def new_record?
      !persisted?
    end

    def mark_for_destruction
      @marked_for_destruction = true
    end

    def marked_for_destruction?
      @marked_for_destruction || false
    end

    alias _destroy marked_for_destruction?
  end
end
