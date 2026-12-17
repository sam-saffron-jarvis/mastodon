# frozen_string_literal: true

module UserRoleAssignments::Counts
  def self.for_roles(role_ids)
    return {} if role_ids.empty?

    User.read { |db| UserRoleAssignments::Queries::Counts.call(db, role_ids:) }.transform_values(&:user_count)
  end
end
