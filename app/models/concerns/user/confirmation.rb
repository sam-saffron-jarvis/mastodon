# frozen_string_literal: true

module User::Confirmation
  extend ActiveSupport::Concern

  class_methods do
    def each_by_confirmation(confirmed:)
      return enum_for(__method__, confirmed:) unless block_given?

      each_user_batch(UserQueries::ByConfirmationBatch, confirmed:) { |row| yield instantiate(row.user_attributes) }
    end
  end

  def confirmed?
    confirmed_at.present?
  end

  def unconfirmed?
    !confirmed?
  end
end
