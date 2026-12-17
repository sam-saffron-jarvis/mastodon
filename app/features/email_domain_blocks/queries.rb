# frozen_string_literal: true

module EmailDomainBlocks
  module Queries
    extend Qsql::Queries

    fragment :parents, 'FROM email_domain_blocks WHERE parent_id IS NULL'
    ParentCount = value 'SELECT COUNT(*) {parents} /*matching*/'
    ParentPage = many 'SELECT * {parents} /*matching*/ ORDER BY id DESC LIMIT :limit OFFSET :offset'
    ParentCount.optional(:matching, "AND domain ILIKE '%' || :domain || '%'")
    ParentPage.optional(:matching, "AND domain ILIKE '%' || :domain || '%'")
    Children = many(<<~SQL).skip_if_empty(:ids)
      SELECT * FROM email_domain_blocks WHERE parent_id = ANY(:ids::bigint[]) ORDER BY id
    SQL
  end
end
