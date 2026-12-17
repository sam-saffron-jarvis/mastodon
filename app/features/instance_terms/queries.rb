# frozen_string_literal: true

module InstanceTerms
  module Queries
    extend Qsql::Queries

    COLUMNS = 'id, changelog, effective_date, notification_sent_at, published_at, text, created_at, updated_at'

    Find = one "SELECT #{COLUMNS} FROM terms_of_services WHERE id = :id LIMIT 1"
    FindByEffectiveDate = one "SELECT #{COLUMNS} FROM terms_of_services WHERE published_at IS NOT NULL AND effective_date = :effective_date LIMIT 1"
    Count = value 'SELECT COUNT(*) FROM terms_of_services'

    HISTORY = "SELECT #{COLUMNS} FROM terms_of_services WHERE published_at IS NOT NULL"
    CHRONOLOGY = 'ORDER BY COALESCE(effective_date, published_at) DESC, id DESC'
    LIVE = "#{HISTORY} AND (effective_date IS NULL OR effective_date < now()) #{CHRONOLOGY}"
    UPCOMING = "#{HISTORY} AND effective_date > now() ORDER BY effective_date, id"
    DRAFTS = "SELECT #{COLUMNS} FROM terms_of_services WHERE published_at IS NULL ORDER BY id DESC"

    Published = many "#{HISTORY} #{CHRONOLOGY}"
    LatestPublished = one "#{HISTORY} #{CHRONOLOGY} LIMIT 1"
    Live = many LIVE
    LatestLive = one "#{LIVE} LIMIT 1"
    Upcoming = many UPCOMING
    NextUpcoming = one "#{UPCOMING} LIMIT 1"
    Drafts = many DRAFTS
    LatestDraft = one "#{DRAFTS} LIMIT 1"

    ExistsByEffectiveDate = value 'SELECT 1 AS one FROM terms_of_services WHERE effective_date = :effective_date LIMIT 1'
    ExistsByEffectiveDateExcept = value 'SELECT 1 AS one FROM terms_of_services WHERE effective_date = :effective_date AND id <> :except_id LIMIT 1'

    SucceededBy = one <<~SQL
      SELECT #{COLUMNS} FROM terms_of_services
      WHERE published_at IS NOT NULL AND effective_date >= :effective_date AND id <> :id
      ORDER BY COALESCE(effective_date, published_at) DESC LIMIT 1
    SQL

    fragment :recipients, <<~SQL
      FROM users u JOIN accounts a ON a.id = u.account_id
      WHERE u.confirmed_at IS NOT NULL AND u.created_at <= :published_at
        AND a.suspended_at IS NULL AND u.current_sign_in_at >= :cutoff
    SQL
    RecipientCount = value 'SELECT COUNT(*) {recipients}'
    RecipientBatch = column 'SELECT u.id {recipients} AND u.id > :after_id ORDER BY u.id LIMIT :limit'

    RequireInterstitial = exec <<~SQL
      UPDATE users u SET require_tos_interstitial = TRUE FROM accounts a
      WHERE a.id = u.account_id AND u.confirmed_at IS NOT NULL AND u.created_at <= :published_at
        AND (a.suspended_at IS NOT NULL OR u.current_sign_in_at IS NULL OR u.current_sign_in_at < :cutoff)
    SQL

    SetEffectiveDate = one <<~SQL
      UPDATE terms_of_services SET effective_date = :effective_date, updated_at = :now
      WHERE id = :id RETURNING effective_date, updated_at
    SQL

    ClaimDistribution = one <<~SQL
      UPDATE terms_of_services SET notification_sent_at = :now, updated_at = :now
      WHERE id = :id AND published_at IS NOT NULL AND notification_sent_at IS NULL RETURNING id
    SQL

    Insert = one <<~SQL
      INSERT INTO terms_of_services (changelog, effective_date, notification_sent_at, published_at, text, created_at, updated_at)
      VALUES (:changelog, :effective_date, :notification_sent_at, :published_at, :text, :created_at, :updated_at)
      RETURNING #{COLUMNS}
    SQL

    UpdateDraft = one <<~SQL
      UPDATE terms_of_services SET changelog = :changelog, effective_date = :effective_date,
        published_at = :published_at, text = :text, updated_at = :updated_at
      WHERE id = :id AND published_at IS NULL RETURNING #{COLUMNS}
    SQL

    Delete = exec 'DELETE FROM terms_of_services WHERE id = :id'
  end
end
