# frozen_string_literal: true

# The opt-in quote lookup shares the stock belongs_to snapshot without leasing
# a Rails adapter. Do not use this key for other application readers.
module NativeQuoteApplicationRead
  AR_VERSION = Gem::Version.new('8.1.4.1')
  SQL = 'SELECT "oauth_applications".* FROM "oauth_applications" WHERE "oauth_applications"."id" = $1 LIMIT $2'
  VISIBILITY_NEUTRAL_OPTIONS = /\A(?:-c (?:lock_timeout=\d+|statement_timeout=\d+|jit=(?:on|off))(?:\s+|\z))*\z/
  private_constant :AR_VERSION, :SQL, :VISIBILITY_NEUTRAL_OPTIONS

  def self.call(association)
    return unless HomeTimelineDatabase.quote_application_reader_available? && ordinary_association?(association)

    model = association.klass
    pool = model.connection_pool
    return unless prepared_primary?(pool) && ActiveRecord.query_transformers.empty?

    id = association.owner._read_attribute('application_id')
    return unless id.is_a?(Integer) && id.bit_length < 64

    key = query_key(model, id)
    return unless key

    pool.query_cache.compute_if_absent(key) do
      # An empty Result is a hit, not a reason to reload via Rails. A declined
      # execution must not leave an entry in the store.
      result = read_direct(model, id)
      return unless result

      result
    end
  end

  def self.ordinary_association?(association)
    return false unless ActiveRecord.gem_version == AR_VERSION && association.instance_of?(ActiveRecord::Associations::BelongsToAssociation)

    model = Doorkeeper::Application
    owner = association.owner
    reflection = association.reflection
    owner.instance_of?(Doorkeeper::AccessToken) && owner.persisted? &&
      owner.method(:application).owner.equal?(Doorkeeper::AccessToken.send(:generated_association_methods)) &&
      association.klass == model && !association.loaded? && !association.send(:violates_strict_loading?) &&
      !reflection.has_scope? && reflection.options == { class_name: model.name, inverse_of: :access_tokens, optional: true } &&
      !model.scope_attributes? && !model.global_current_scope && !Doorkeeper::AccessToken.default_scopes? &&
      model.table_name == 'oauth_applications' && model.send(:schema_loaded?) && model.instance_variable_get(:@primary_key) == 'id' &&
      reflection.foreign_key == 'application_id' && reflection.association_primary_key == 'id'
  end

  def self.prepared_primary?(pool)
    return false unless pool.db_config.adapter == 'postgresql' && !ActiveRecord.disable_prepared_statements
    return false if ActiveSupport::IsolatedExecutionState[:active_record_prepared_statements_disabled_cache].present?

    config = pool.db_config.configuration_hash
    pool.db_config.adapter_class.type_cast_config_to_boolean(config.fetch(:prepared_statements, true)) &&
      config.values_at(:schema_search_path, :schema_order, :variables, :options, :service).all?(&:blank?) && config[:default_timezone].nil? &&
      ENV['PGSERVICE'].blank? && VISIBILITY_NEUTRAL_OPTIONS.match?(ENV['PGOPTIONS'].to_s)
  end

  def self.query_key(model, id)
    # The unscoped belongs_to StatementCache builds this predicate and limit.
    # Reproduce its substitute/BindMap without AssociationScope's adapter lease.
    statement_cache = ActiveRecord::StatementCache
    relation = model.unscoped.where(id: statement_cache::Substitute.new).limit(1)
    collector = Arel::Collectors::Composite.new(Arel::Collectors::SQLString.new, Arel::Collectors::Bind.new)
    collector.retryable = collector.preparable = true
    sql, unbound = Arel::Visitors::PostgreSQL.new(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter).compile(relation.arel.ast, collector)
    return unless sql == SQL

    binds = statement_cache::BindMap.new(unbound).bind([id])
    [sql, binds] if binds.map(&:value_for_database) == [id, 1]
  end

  def self.read_direct(model, id)
    HomeTimelineDatabase.with(connection_owner: model) do |db|
      pg = db.pg
      next unless !pg.finished? && pg.status == PG::CONNECTION_OK && pg.transaction_status == PG::PQTRANS_IDLE && pg.pipeline_status == PG::PQ_PIPELINE_OFF
      next unless pg.parameter_status('DateStyle')&.start_with?('ISO,')

      # Keep the PG result, including column metadata on a zero-row result.
      # The typed query's id predicate is unique, so it returns the same rows
      # as Rails' LIMIT 1 projection for this primary key.
      statement = NativeApiAuthQueries::FindApplication.variant.compile!(db)
      result = db.exec(statement, [id])
      stock_result(result, model)
    rescue Qsql::SchemaMismatch, PG::Error, Mastodon::Persistence::StatementInvalid => e
      raise unless QsqlReadFallback.recoverable?(e, db)
    ensure
      result&.clear
    end
  end

  def self.stock_result(result, model)
    fields = result.fields
    return unless result.ntuples <= 1 && fields == model.column_names

    # Rails' PostgreSQLAdapter#cast_result uses these OID types. The pinned
    # qsql/pg decoders match Rails' raw int8, bool, string and UTC Time values.
    types = fields.each_index.map { |i| stock_type(result.ftype(i)) }
    return if types.any?(&:nil?)

    rows = result.values
    # Non-finite timestamps take a different decoder path in pg's text and
    # binary formats. Let stock handle those rather than warming its cache.
    return if rows.any? { |row| fields.each_index.any? { |i| result.ftype(i) == 1114 && !(row[i].nil? || row[i].is_a?(Time)) } }

    ActiveRecord::Result.new(fields, rows, types, affected_rows: result.cmd_tuples)
  end

  def self.stock_type(oid)
    case oid
    when 16 then defined?(ActiveRecord::Type::Boolean) ? ActiveRecord::Type::Boolean.new : ActiveModel::Type::Boolean.new
    when 20 then defined?(ActiveRecord::Type::Integer) ? ActiveRecord::Type::Integer.new(limit: 8) : ActiveModel::Type::Integer.new(limit: 8)
    when 25 then defined?(ActiveRecord::Type::Text) ? ActiveRecord::Type::Text.new : ActiveModel::Type::String.new
    when 1043 then defined?(ActiveRecord::Type::String) ? ActiveRecord::Type::String.new.freeze : ActiveModel::Type::String.new.freeze
    when 1114
      if defined?(ActiveRecord::ConnectionAdapters::PostgreSQL::OID::Timestamp)
        ActiveRecord::ConnectionAdapters::PostgreSQL::OID::Timestamp.new.freeze
      else
        ActiveModel::Type::DateTime.new
      end
    end
  end
  private_class_method :ordinary_association?, :prepared_primary?, :query_key, :read_direct, :stock_result, :stock_type
end
