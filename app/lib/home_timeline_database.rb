# frozen_string_literal: true

# The home timeline's typed production reads do not need a Rails adapter.
# Tests and development retain the usual transaction and reload behavior.
module HomeTimelineDatabase
  LIBPQ_OPTIONS = PG::Connection.conndefaults.map { |option| option.fetch(:keyword).to_sym }.freeze
  DEFAULT_POOL_SIZE = 2
  class ReadOnlyPolicy
    def check_write!(statement)
      raise ActiveRecord::ReadOnlyError, "#{statement.label}: home timeline reads cannot write"
    end

    def translate_error(error) = error
  end

  class TokenTrackingPolicy < ReadOnlyPolicy
    def check_write!(statement)
      return if statement.label.to_s == 'NativeApiAuthQueries::TrackLastUse' && ApplicationRecord.current_role == :writing && !ApplicationRecord.current_preventing_writes

      super
    end
  end

  READ_ONLY = ReadOnlyPolicy.new.freeze
  TOKEN_TRACKING = TokenTrackingPolicy.new.freeze
  private_constant :LIBPQ_OPTIONS, :DEFAULT_POOL_SIZE, :ReadOnlyPolicy, :TokenTrackingPolicy, :READ_ONLY, :TOKEN_TRACKING

  module_function

  def configure(configs, qsql, replica:)
    return unless Rails.env.production?

    primary = configs.configs_for(env_name: Rails.env, name: 'primary', include_hidden: true)
    reader = configs.configs_for(env_name: Rails.env, name: 'replica', include_hidden: true) if replica
    writer = build_pool(primary, qsql)
    @pools = { writing: writer, reading: reader ? build_pool(reader, qsql) : writer }.freeze
  end

  def with(connection_owner: Status)
    return Qsql.source.with(connection_owner:) { |db| yield db } unless @pools

    @pools.fetch(ApplicationRecord.current_role).with do |db|
      db.policy ||= READ_ONLY
      yield db
    end
  end

  def track_last_use(...)
    with(connection_owner: Doorkeeper::AccessToken) do |db|
      if @pools
        db.policy = TOKEN_TRACKING
        begin
          NativeApiAuthQueries::TrackLastUse.call(db, ...)
        ensure
          db.policy = READ_ONLY
        end
      else
        NativeApiAuthQueries::TrackLastUse.call(db, ...)
      end
    end
  end

  def build_pool(config, qsql)
    options = config.configuration_hash
    params = options.slice(*LIBPQ_OPTIONS).compact
    params[:dbname] = options[:database] if options[:database].present?
    params[:user] = options[:username] if options[:username].present?
    prepare = qsql.prepare && ActiveModel::Type::Boolean.new.cast(options[:prepared_statements]) != false
    # These connections are in addition to the web process's existing Rails pool.
    size = [config.pool, DEFAULT_POOL_SIZE].min
    Qsql::Pool.new(size:, checkout_timeout: config.checkout_timeout, prepare:,
                   max_prepared: qsql.max_prepared, pooler: qsql.pooler) do
      connect(params, options)
    end
  end
  private_class_method :build_pool

  def connect(params, options)
    pg = PG.connect(**params)
    pg.set_client_encoding(options[:encoding]) if options[:encoding]
    # Do not set default_transaction_read_only: transaction pooling could
    # return the same server connection to the writer. Guard qsql statements
    # in the caller instead.
    settings = (options[:variables] || {}).except(:timezone).transform_keys(&:to_s)
    settings['TimeZone'] = 'UTC'
    settings['search_path'] = options[:schema_search_path] if options[:schema_search_path]
    settings.each do |key, value|
      pg.exec_params('SELECT set_config($1, $2, false)', [key, value.to_s]).clear unless value == :default || value.nil?
    end
    pg
  rescue Exception
    pg&.finish
    raise
  end
  private_class_method :connect
end
