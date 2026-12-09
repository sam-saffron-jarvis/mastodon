# frozen_string_literal: true

module OEmbedStatusQueries
  extend Qsql::Queries

  Find = one(<<~SQL.squish).row do
    SELECT id, account_id, visibility NOT IN (0, 1) AS hidden
    FROM statuses
    WHERE id = :id AND deleted_at IS NULL
  SQL
    def hidden? = hidden
    def to_param = id.to_s

    # The existing serializer uses the real account's URL and handle methods.
    # Do not look up an account at all when the status is hidden.
    def account
      return @account if defined?(@account)

      @account = Account.find_by(id: account_id)
    end
  end
end
