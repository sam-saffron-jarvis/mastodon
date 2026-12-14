# frozen_string_literal: true

module User::Confirmation
  extend ActiveSupport::Concern

  class_methods do
    def confirmed
      User.where.not(confirmed_at: nil)
    end

    def unconfirmed
      User.where(confirmed_at: nil)
    end
  end

  def confirmed?
    confirmed_at.present?
  end

  def unconfirmed?
    !confirmed?
  end
end
