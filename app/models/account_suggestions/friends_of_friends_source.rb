# frozen_string_literal: true

class AccountSuggestions::FriendsOfFriendsSource < AccountSuggestions::Source
  def get(account, limit: DEFAULT_LIMIT)
    source_query(account, limit: limit)
      .map { |id, _frequency, _followers_count| [id, key] }
  end

  def source_query(account, limit: DEFAULT_LIMIT)
    rows = with_db { |db| AccountSuggestions::Queries::FriendsOfFriends.call(db, account_id: account.id, limit: limit) }
    rows.map { |row| [row.id, row.frequency, row.followers_count] }
  end

  private

  def key
    :friends_of_friends
  end
end
