# frozen_string_literal: true

module AccountSearch::Database
  DISALLOWED_TSQUERY_CHARACTERS = /['?\\:‘’]/
  DEFAULT_LIMIT = 10

  def self.search(terms, limit: DEFAULT_LIMIT, offset: 0)
    search_with(AccountSearch::Queries::PublicMatches, terms, limit:, offset:)
  end

  def self.for_viewer(terms, viewer_id:, following: false, limit: DEFAULT_LIMIT, offset: 0)
    query = following ? AccountSearch::Queries::FollowedMatches : AccountSearch::Queries::ViewerMatches
    search_with(query, terms, id: viewer_id, limit:, offset:)
  end

  def self.search_with(query, terms, **binds)
    tsquery = "' #{terms.gsub(DISALLOWED_TSQUERY_CHARACTERS, ' ')} ':*"
    rows = Account.read { |db| query.call(db, tsquery:, **binds) }
    rows.map { |row| Account.instantiate(row.account_attributes) }
  end
  private_class_method :search_with
end
