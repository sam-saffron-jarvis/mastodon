# frozen_string_literal: true

# Every remaining statement against domain_allows. The DomainAllow ActiveRecord
# model is retired; this module is the only application-level SQL surface for
# the table. Admin::DomainAllow log targets are resolved separately.
module NativeDomainAllowQueries
  extend Qsql::Queries

  # rubocop:disable Rails/SquishedSQLHeredocs -- The standalone qsql check does not load Active Support.
  # The retired model's `find_by(domain:)` shape: first row for the domain,
  # with no explicit order.
  Find = one <<~SQL
    SELECT id, domain, created_at, moderation_subscription_id
    FROM domain_allows
    WHERE domain = :domain
    LIMIT 1
  SQL

  # `find(id)`/`set_domain_allow` lookup shape.
  FindById = one <<~SQL
    SELECT id, domain, created_at, moderation_subscription_id
    FROM domain_allows
    WHERE id = :id
    LIMIT 1
  SQL

  # Uniqueness validation (`validates :domain, uniqueness: true`). A persisted
  # candidate excludes its own row, like ActiveRecord's uniqueness validator.
  Exists = value <<~SQL
    SELECT 1 AS present
    FROM domain_allows
    WHERE domain = :domain /*exclude_id*/
    LIMIT 1
  SQL

  Exists.optional(:exclude, exclude_id: 'AND id <> :exclude_id')

  # Stock INSERT: sequence id, both timestamps from the same value and the
  # column default for a blank domain.
  Insert = one <<~SQL
    INSERT INTO domain_allows (domain, moderation_subscription_id, created_at, updated_at)
    VALUES (:domain, :moderation_subscription_id, :now, :now)
    RETURNING id, domain, created_at, moderation_subscription_id
  SQL

  # `destroy` deletes by primary key.
  Delete = exec <<~SQL
    DELETE FROM domain_allows
    WHERE id = :id
  SQL

  Count = value <<~SQL
    SELECT count(*)
    FROM domain_allows
  SQL

  # Keep the unordered shape of stock `pluck(:domain)`: imposing an id
  # order changes CSV bytes after heap rewrites or out-of-order inserts.
  Domains = column <<~SQL
    SELECT domain
    FROM domain_allows
  SQL

  # `where(domain: [...]).pluck(:domain)` for the moderation suggestion view.
  MatchingDomains = column <<~SQL
    SELECT domain
    FROM domain_allows
    WHERE domain = ANY(:domains::varchar[])
  SQL

  # Admin instance list preload: one statement for the page's domains instead
  # of the retired `includes(:domain_allow)` association preload.
  ForDomains = many <<~SQL
    SELECT id, domain, created_at, moderation_subscription_id
    FROM domain_allows
    WHERE domain = ANY(:domains::varchar[])
  SQL

  # Paginable.paginate_by_max_id / paginate_by_min_id: id ordering with
  # half-open bounds and the same LIMIT contract.
  Page = many <<~SQL
    SELECT id, domain, created_at, moderation_subscription_id
    FROM domain_allows
    WHERE TRUE /*max_id*/ /*since_id*/ /*min_id*/
    ORDER BY id /*direction*/
    LIMIT :limit
  SQL

  Page.optional(:before, max_id: 'AND id < :max_id')
    .optional(:since, since_id: 'AND id > :since_id')
    .optional(:after_min, min_id: 'AND id > :min_id')
    .optional(:backward, direction: 'DESC')
    .optional(:forward, direction: 'ASC')

  # ProcessModerationListsService#collect_retractions! iterates the rows a
  # subscription manages, excluding its current accept targets, in primary-key
  # order (find_each).
  Managed = many <<~SQL
    SELECT id, domain, created_at, moderation_subscription_id
    FROM domain_allows
    WHERE moderation_subscription_id = :moderation_subscription_id /*keep*/ /*after*/
    ORDER BY id
    LIMIT :limit
  SQL

  Managed.optional(:keep, keep: 'AND domain <> ALL(:keep::varchar[])')
    .optional(:after, after: 'AND id > :after')
  # rubocop:enable Rails/SquishedSQLHeredocs
end
