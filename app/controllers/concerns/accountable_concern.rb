# frozen_string_literal: true

module AccountableConcern
  extend ActiveSupport::Concern

  def log_action(action, target, **)
    Admin::ActionLog.create!(account_id: current_account.id, action:, target:, **)
  end
end
