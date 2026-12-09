# frozen_string_literal: true

module NativeAdminAccount
  module_function

  def hydrate(row)
    account = instantiate(Account, row.account_attributes)
    user = instantiate(User, row.user_attributes)
    preload(account, :account_stat, instantiate(AccountStat, row.stat_attributes))
    preload(account, :user, user)
    if user
      preload(user, :role, instantiate(UserRole, row.role_attributes)) if user.role_id
      preload(user, :invite_request, instantiate(UserInviteRequest, row.request_attributes))
    end
    account
  end

  def instantiate(model, attributes)
    model.instantiate(attributes.except(*model.ignored_columns)) if attributes
  end

  def preload(record, association_name, target)
    association = record.association(association_name)
    association.set_inverse_instance(target) if target
    association.target = target
  end
end
