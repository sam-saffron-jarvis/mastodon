# frozen_string_literal: true

# See also: USERNAME_RE in the Account class

class UniqueUsernameValidator < ActiveModel::Validator
  def validate(account)
    return if account.username.blank?

    parts = [account.domain.nil? ? :local : :remote]
    binds = { username: account.username }
    binds[:domain] = account.domain unless account.domain.nil?
    if account.persisted?
      parts << :except_id
      binds[:id] = account.id
    end

    taken = Account.read { |db| AccountQueries::ExistsByUsernameAndDomain.variant(*parts).call(db, **binds) }
    account.errors.add(:username, :taken) if taken
  end
end
