# frozen_string_literal: true

module Account::Search
  extend ActiveSupport::Concern

  DISALLOWED_TSQUERY_CHARACTERS = /['?\\:‘’]/
  DEFAULT_LIMIT = 10

  class_methods do
    def search_for(terms, limit: DEFAULT_LIMIT, offset: 0)
      read_ranked_accounts(AccountQueries::Search, tsquery: search_query(terms), limit:, offset:)
    end

    def advanced_search_for(terms, account, limit: DEFAULT_LIMIT, following: false, offset: 0)
      query = following ? AccountQueries::AdvancedSearchFollowing : AccountQueries::AdvancedSearch
      read_ranked_accounts(query, id: account.id, tsquery: search_query(terms), limit:, offset:)
    end

    def search_query(terms)
      "' #{terms.gsub(DISALLOWED_TSQUERY_CHARACTERS, ' ')} ':*"
    end
    private :search_query

    def read_ranked_accounts(query, **binds)
      rows = read { |db| query.call(db, **binds) }
      rows.map { |row| instantiate(row.account_attributes).tap { |account| account.rank = row.rank } }
    end
    private :read_ranked_accounts
  end

  def searchable_text
    PlainTextFormatter.new(note, local?).to_s if discoverable?
  end

  def searchable_properties
    [].tap do |properties|
      properties << 'bot' if bot?
      properties << 'verified' if fields.any?(&:verified?)
      properties << 'discoverable' if discoverable?
    end
  end
end
