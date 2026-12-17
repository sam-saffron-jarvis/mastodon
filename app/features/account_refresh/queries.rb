# frozen_string_literal: true

module AccountRefresh
  module Queries
    extend Qsql::Queries

    DomainHasFeaturePolicy = value <<~SQL
      SELECT 1 AS one FROM accounts
      WHERE lower(domain) = lower(:domain) AND id <> :id AND feature_approval_policy <> 0 LIMIT 1
    SQL
  end
end
