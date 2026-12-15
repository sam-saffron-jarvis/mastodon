# frozen_string_literal: true

module TermsOfServiceQueries
  extend Qsql::Queries

  COLUMNS = 'id, changelog, effective_date, notification_sent_at, published_at, text, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM terms_of_services WHERE id = :id LIMIT 1"
  FindByEffectiveDate = one "SELECT #{COLUMNS} FROM terms_of_services WHERE published_at IS NOT NULL AND effective_date = :effective_date LIMIT 1"
  Count = value 'SELECT COUNT(*) FROM terms_of_services'

  Collection = many <<~SQL
    SELECT #{COLUMNS} FROM terms_of_services
    WHERE TRUE /*published*/ /*live*/ /*upcoming*/ /*draft*/
    /*order_chronological_desc*/ /*order_effective_asc*/ /*order_id_desc*/ /*order_id_asc*/ /*limit*/
  SQL
  Collection.optional(:published, 'AND published_at IS NOT NULL')
    .optional(:live, 'AND published_at IS NOT NULL AND (effective_date IS NULL OR effective_date < now())')
    .optional(:upcoming, 'AND published_at IS NOT NULL AND effective_date IS NOT NULL AND effective_date > now()')
    .optional(:draft, 'AND published_at IS NULL')
    .optional(:order_chronological_desc, 'ORDER BY COALESCE(effective_date, published_at) DESC')
    .optional(:order_effective_asc, 'ORDER BY effective_date ASC')
    .optional(:order_id_desc, 'ORDER BY id DESC')
    .optional(:order_id_asc, 'ORDER BY id ASC')
    .optional(:limit, 'LIMIT :limit')

  ExistsByEffectiveDate = value 'SELECT 1 AS one FROM terms_of_services WHERE effective_date = :effective_date LIMIT 1'
  ExistsByEffectiveDateExcept = value 'SELECT 1 AS one FROM terms_of_services WHERE effective_date = :effective_date AND id <> :except_id LIMIT 1'

  SucceededBy = one <<~SQL
    SELECT #{COLUMNS} FROM terms_of_services
    WHERE published_at IS NOT NULL AND effective_date >= :effective_date AND id <> :id
    ORDER BY COALESCE(effective_date, published_at) DESC LIMIT 1
  SQL

  Recipients = column <<~SQL
    SELECT u.id FROM users u JOIN accounts a ON a.id = u.account_id
    WHERE u.confirmed_at IS NOT NULL AND u.created_at <= :published_at
      AND a.suspended_at IS NULL AND u.current_sign_in_at >= :cutoff
    ORDER BY u.id
  SQL

  RequireInterstitial = exec <<~SQL
    UPDATE users u SET require_tos_interstitial = TRUE FROM accounts a
    WHERE a.id = u.account_id AND u.confirmed_at IS NOT NULL AND u.created_at <= :published_at
      AND (a.suspended_at IS NOT NULL OR u.current_sign_in_at IS NULL OR u.current_sign_in_at < :cutoff)
  SQL

  SetEffectiveDate = one <<~SQL
    UPDATE terms_of_services SET effective_date = :effective_date, updated_at = :now
    WHERE id = :id RETURNING effective_date, updated_at
  SQL

  MarkNotified = one <<~SQL
    UPDATE terms_of_services SET notification_sent_at = :now, updated_at = :now
    WHERE id = :id RETURNING notification_sent_at, updated_at
  SQL

  Insert = one <<~SQL
    INSERT INTO terms_of_services (changelog, effective_date, notification_sent_at, published_at, text, created_at, updated_at)
    VALUES (:changelog, :effective_date, :notification_sent_at, :published_at, :text, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE terms_of_services SET changelog = :changelog, effective_date = :effective_date, notification_sent_at = :notification_sent_at,
      published_at = :published_at, text = :text, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM terms_of_services WHERE id = :id'
end
