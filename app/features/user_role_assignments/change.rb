# frozen_string_literal: true

module UserRoleAssignments::Change
  # The controller authorizes the target's current role. The role submitted
  # by the operator must not outrank them either.
  def self.call(user, role_id:, operator_role:)
    user.role_id = role_id
    valid = user.valid?
    if user.role&.overrides?(operator_role)
      user.errors.add(:role_id, :elevated)
      return false
    end

    valid && user.save(validate: false)
  end
end
