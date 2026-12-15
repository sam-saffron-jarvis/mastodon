# frozen_string_literal: true

class BackupPolicy < ApplicationPolicy
  MIN_AGE = 6.days

  def create?
    user_signed_in? && !Backup.recent_for_user?(current_user.id, since: MIN_AGE.ago)
  end
end
