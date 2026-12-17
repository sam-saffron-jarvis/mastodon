# frozen_string_literal: true

module TrendReview
  module Queries
    extend Qsql::Queries

    Links = many(<<~SQL).index_by(:preview_card_id).skip_if_empty(:ids)
      SELECT * FROM preview_card_trends WHERE preview_card_id = ANY(:ids::bigint[])
    SQL

    # A tag may have separate rows per language; the mail's singular trend
    # reader needs just one row per tag.
    Tags = many(<<~SQL).index_by(:tag_id).skip_if_empty(:ids)
      SELECT DISTINCT ON (tag_id) * FROM tag_trends
      WHERE tag_id = ANY(:ids::bigint[]) ORDER BY tag_id, id
    SQL

    Statuses = many(<<~SQL).index_by(:status_id).skip_if_empty(:ids)
      SELECT * FROM status_trends WHERE status_id = ANY(:ids::bigint[])
    SQL
  end
end
