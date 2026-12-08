# frozen_string_literal: true

module Filters
  class StatusRule
    include ActiveModel::Model
    include ActiveModel::Attributes
    include ActiveModel::Serialization

    attribute :id, :integer, limit: 8
    attribute :custom_filter_id, :integer, limit: 8
    attribute :status_id, :integer, limit: 8
    attribute :created_at, :datetime
    attribute :updated_at, :datetime

    attr_accessor :status, :account, :duplicate

    validates :status, presence: { message: :required }
    validate :validate_uniqueness
    validate :validate_status_access, if: -> { account && status }

    def self.model_name
      @model_name ||= ActiveModel::Name.new(self, nil, 'CustomFilterStatus')
    end

    def self.i18n_scope
      :activerecord
    end

    private

    def validate_uniqueness
      errors.add(:status_id, :taken) if duplicate
    end

    def validate_status_access
      errors.add(:status_id, :invalid) unless StatusPolicy.new(account, status).show?
    end
  end
end
