# frozen_string_literal: true

class Quotes::Policy < StatusPolicy
  def quote?
    show? && !blocking_author? && record.quote_policy_for_account(current_account) != :denied
  end

  private

  def blocking_author?
    current_account&.blocking?(author, source: Quotes::BlockReads)
  end

  def author_blocking?
    current_account&.blocked_by?(author, source: Quotes::BlockReads)
  end
end
