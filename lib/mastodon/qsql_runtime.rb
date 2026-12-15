# frozen_string_literal: true

require 'erb'
require 'yaml'
require 'set'
require_relative 'request_token'

module Mastodon
  # AR-free runtime support for Mastodon.
  #
  # When QSQL_AR_FREE=1 the application boots without the Active Record railtie
  # and Qsql.with uses a standalone pair of Qsql::Pool connections opened
  # directly from config/database.yml with libpq (no Active Record pool,
  # adapter, lease or record). Development/test keep the stock Rails source so
  # fixtures and existing specs continue to work.
  module QsqlRuntime
    ROLE_KEY = :qsql_runtime_role
    TX_KEY = :qsql_runtime_tx

    module_function

    def ar_free?
      ENV['QSQL_AR_FREE'] == '1'
    end

    # Whether an object can own a qsql Rails-mode adapter lease. Plain
    # ActiveModel classes (and Setting's setting-key method_missing) are not
    # Active Record models, so callers passing them as connection_owner would
    # otherwise call lease_connection/with_connection on the wrong object.
    def active_record_connection_owner?(owner)
      return false unless defined?(ActiveRecord::Base)

      (owner.is_a?(Class) && owner <= ActiveRecord::Base) || owner.is_a?(ActiveRecord::Base)
    end

    # In Rails mode qsql leases through an Active Record connection owner. Plain
    # models and older callers may still pass themselves; map those to the
    # default AR owner instead of falling through a model's dynamic methods.
    # AR-free mode uses StandaloneSource, whose with/transaction ignore owner.
    def install_ar_owner_compat!
      return unless defined?(Qsql::Rails)
      return if @ar_owner_compat_installed

      if defined?(Qsql::Rails::Source)
        source_compat = Module.new do
          def with(connection_owner: ActiveRecord::Base)
            owner = Mastodon::QsqlRuntime.active_record_connection_owner?(connection_owner) ? connection_owner : ActiveRecord::Base
            super(connection_owner: owner)
          end

          def transaction(connection_owner: ActiveRecord::Base, **options)
            owner = Mastodon::QsqlRuntime.active_record_connection_owner?(connection_owner) ? connection_owner : ActiveRecord::Base
            super(connection_owner: owner, **options)
          end
        end
        Qsql::Rails::Source.prepend(source_compat)
      end

      if defined?(Qsql::Rails::DirectSource)
        direct_compat = Module.new do
          def with(connection_owner: nil, allowed_writes: nil)
            owner = Mastodon::QsqlRuntime.active_record_connection_owner?(connection_owner) ? connection_owner : nil
            super(connection_owner: owner, allowed_writes: allowed_writes)
          end
        end
        Qsql::Rails::DirectSource.prepend(direct_compat)
      end

      @ar_owner_compat_installed = true
    end

    # Scope the standalone source to the reader pool, matching
    # DatabaseHelper.with_read_replica when a replica is configured.
    def with_role(role)
      previous = Thread.current[ROLE_KEY]
      Thread.current[ROLE_KEY] = role
      yield
    ensure
      Thread.current[ROLE_KEY] = previous
    end

    def current_role
      Thread.current[ROLE_KEY] || :writing
    end

    def replica_enabled?
      ENV['REPLICA_DB_NAME'] || ENV['REPLICA_DB_HOST'] || ENV.fetch('REPLICA_DATABASE_URL', nil)
    end

    def database_configuration
      path = Rails.root.join('config/database.yml')
      rendered = ERB.new(File.read(path)).result
      yaml = YAML.safe_load(rendered, aliases: true, permitted_classes: [Symbol])
      env = yaml.fetch(Rails.env.to_s)
      primary = env.fetch('primary')
      replica = env['replica']
      [primary, replica]
    rescue KeyError => e
      raise Qsql::Error, "qsql runtime database configuration is missing #{e.key.inspect} for #{Rails.env}"
    end

    # Map a Rails database.yml entry to libpq connection options. Only safe,
    # documented libpq keys are forwarded; no URL secret is logged.
    def libpq_params(config)
      {
        host: config['host'],
        port: config['port'],
        dbname: config['database'],
        user: config['username'],
        password: config['password'],
        sslmode: config['sslmode'],
        connect_timeout: config['connect_timeout'],
        application_name: 'mastodon-qsql',
      }.compact.transform_keys(&:to_sym)
    end

    # Qsql's Rails source translates PG errors through Qsql::Rails.translate_pg_error.
    # Route that through the app-owned boundary in every mode: Rails/test aliases
    # the real AR classes, AR-free uses Mastodon::Persistence classes. qsql-native
    # errors and non-PG errors pass through untouched.
    def install_error_compat!
      return unless defined?(Qsql::Rails)
      return if @error_compat_installed

      Qsql::Rails.singleton_class.prepend(QsqlRailsErrorCompat)
      @error_compat_installed = true
    end

    # qsql's Railtie constructs its placeholder Rails/Direct source during
    # initialization and validates Active Record's PG translation hook there.
    # In AR-free mode our StandaloneSource replaces that source before boot;
    # skip only the Active Record compatibility probe so the library is not
    # loaded merely to initialize the placeholder.
    def install_ar_free_qsql_compat!
      return unless ar_free?
      return unless defined?(Qsql::Rails)
      return if @ar_free_qsql_compat_installed

      Qsql::Rails.singleton_class.prepend(QsqlRailsArFreeCompat)
      @ar_free_qsql_compat_installed = true
    end

    module QsqlRailsArFreeCompat
      def check_pg_error_translation!
        return if Mastodon::QsqlRuntime.ar_free?

        super
      end
    end

    module QsqlRailsErrorCompat
      def translate_pg_error(_adapter, error, statement = nil, params = nil)
        Mastodon::Persistence.translate_pg_error(error, statement, params)
      end
    end

    def translate_pg_error(error, statement = nil, params = nil)
      return error unless defined?(Mastodon::Persistence)

      Mastodon::Persistence.translate_pg_error(error, statement, params)
    end

    class NullTransaction
      def open? = false
      def closed? = true
      alias blank? closed?
      def joinable? = false
      def state = nil
      def uuid = nil

      def before_commit(*_args, **_options, &block)
        raise ArgumentError, 'before_commit requires a block' unless block

        block.call
      end

      def after_commit(*_args, **_options, &block)
        raise ArgumentError, 'after_commit requires a block' unless block

        block.call
      end

      def after_rollback(*_args, **_options); end
    end

    NULL_TRANSACTION = NullTransaction.new.freeze

    # Rails' ActiveRecord::Transaction contract for the AR-free standalone
    # runtime. Records enrolled with add_record run their commit/rollback
    # callbacks before the public after_commit/after_rollback blocks, matching
    # ActiveRecord's callback ordering and savepoint promotion.
    class Transaction
      def initialize
        @after_commit = []
        @after_rollback = []
        @before_commit = []
        @records = []
        @closed = false
      end

      def open? = !@closed
      def closed? = @closed
      alias blank? closed?
      def joinable? = open?

      def add_record(record, _ensure_finalize = true)
        raise_closed! if @closed

        @records << record
        self
      end

      def before_commit(*_args, **_options, &block)
        raise_closed! if @closed
        raise ArgumentError, 'before_commit requires a block' unless block

        @before_commit << block
        self
      end

      def after_commit(*args, **options, &block)
        raise_closed! if @closed

        on = options[:on]
        raise ArgumentError, "unsupported after_commit option #{on.inspect}" if on && on != :commit
        raise ArgumentError, 'after_commit requires a block' unless block

        @after_commit << block
        self
      end

      def after_rollback(*_args, **_options, &block)
        raise_closed! if @closed
        raise ArgumentError, 'after_rollback requires a block' unless block

        @after_rollback << block
        self
      end

      def commit! # :nodoc:
        return if @closed

        @closed = true
        @before_commit.each(&:call)
        @before_commit.clear
        run_records(:commit)
        callbacks = @after_commit.dup
        clear_callbacks
        callbacks.each(&:call)
      end

      def rollback! # :nodoc:
        return if @closed

        @closed = true
        run_records(:rollback)
        callbacks = @after_rollback.dup
        clear_callbacks
        callbacks.each(&:call)
      end

      def merge!(other) # :nodoc:
        @before_commit.concat(other.instance_variable_get(:@before_commit))
        @after_commit.concat(other.instance_variable_get(:@after_commit))
        @after_rollback.concat(other.instance_variable_get(:@after_rollback))
        @records.concat(other.instance_variable_get(:@records))
        other.discard!
        self
      end

      def discard! # :nodoc:
        clear_callbacks
        @closed = true
      end

      private

      def clear_callbacks
        @before_commit.clear
        @after_commit.clear
        @after_rollback.clear
        @records.clear
      end

      def raise_closed!
        raise Mastodon::Persistence::Error, 'Cannot register callbacks on a finalized transaction'
      end

      def run_records(action)
        records = @records.dup
        return if records.empty?

        unique = records.uniq(&:__id__)
        candidates = records.each_with_object({}) do |record, result|
          next unless record.trigger_transactional_callbacks?

          earlier = result[record]
          next if earlier && commit_callbacks_on_first_saved_instances?(record)
          next if earlier&.respond_to?(:destroyed?) && earlier.destroyed? && !(record.respond_to?(:destroyed?) && record.destroyed?)

          if earlier && earlier.respond_to?(:_new_record_before_last_commit)
            record._new_record_before_last_commit = earlier._new_record_before_last_commit if record.respond_to?(:_new_record_before_last_commit=)
          end
          result[record] = record
        end

        index = 0
        begin
          while index < unique.length
            record = unique[index]
            index += 1
            should_run_callbacks = candidates[record]&.__id__ == record.__id__
            if action == :commit
              record.before_committed! if should_run_callbacks && record.respond_to?(:before_committed!)
              record.committed!(should_run_callbacks: should_run_callbacks)
            else
              record.rolledback!(force_restore_state: true, should_run_callbacks: should_run_callbacks)
            end
          end
        ensure
          while index < unique.length
            record = unique[index]
            index += 1
            if action == :commit
              record.committed!(should_run_callbacks: false)
            else
              record.rolledback!(force_restore_state: true, should_run_callbacks: false)
            end
          end
        end
      end

      def commit_callbacks_on_first_saved_instances?(record)
        record.class.respond_to?(:run_commit_callbacks_on_first_saved_instances_in_transaction) &&
          record.class.run_commit_callbacks_on_first_saved_instances_in_transaction
      end
    end

    # The small connection-shaped facade needed by existing AR-free callers
    # using ApplicationRecord.with_connection / lease_connection. It exposes
    # only the transaction hooks those callers use; database work still goes
    # through the explicit qsql statements and StandaloneSource.
    class Connection
      def transaction(requires_new: false, isolation: nil)
        Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new:, isolation:) do |_db, tx|
          yield tx
        end
      end

      def transaction_open? = Qsql.source.respond_to?(:transaction_open?) && Qsql.source.transaction_open?

      def add_transaction_record(record, ensure_finalize = true)
        tx = QsqlRuntime.current_transaction
        raise Mastodon::Persistence::Error, 'no open transaction for add_transaction_record' unless tx.open?

        tx.add_record(record, ensure_finalize)
      end

      def query_cache_enabled = false
      def preventing_writes? = false
    end

    def current_transaction
      state = Thread.current[TX_KEY]
      return NULL_TRANSACTION unless state && state[:depth].to_i.positive?

      state[:transaction] || NULL_TRANSACTION
    end

    def connection
      @connection ||= Connection.new
    end

    # Write policy for direct qsql pools. Reads are unrestricted; writes must be
    # exact, validated query labels from config.qsql.allowed_writes. A scoped
    # lease may narrow (never widen) that set. The reader pool has no grants.
    class Policy
      def initialize(source, granted)
        @source = source
        @granted = granted
        @scope = nil
      end

      def check_transaction! = nil
      def scoped_writes? = !@scope.nil?

      def with_scope(labels)
        previous = @scope
        @scope = previous ? previous & labels : labels
        yield
      ensure
        @scope = previous
      end

      def check_write_allowed!(statement)
        label = statement.label
        unless @source.writes_validated?
          raise read_only_error(label, statement, 'cannot run before config.qsql.allowed_writes passes validation')
        end

        allowed = @scope || @granted
        return if allowed.include?(label)

        reason = if !@granted.include?(label)
                   "is not in config.qsql.allowed_writes; add #{label.inspect} to allow it on direct pools"
                 else
                   'is not permitted by this lease; pass allowed_writes: with the exact label'
                 end
        raise read_only_error(label, statement, reason)
      end

      def check_write!(statement)
        check_write_allowed!(statement)
        RequestToken.invalidate
      end

      def translate_pg_error(error, statement = nil, params = nil)
        QsqlRuntime.translate_pg_error(error, statement, params)
      end

      private

      def read_only_error(label, statement, reason)
        Mastodon::Persistence::ReadOnlyError.new("#{label}: write query (#{statement.write_reason}) #{reason}")
      end
    end

    # Independent qsql connection source backed by Qsql::Pool over raw
    # PG::Connection objects. Implements the Source API expected by Qsql.with,
    # Qsql.source.with(connection_owner:) and Qsql.source.transaction.
    class StandaloneSource
      attr_reader :primary_pool, :reader_pool

      def initialize(pool_size:, allowed_writes:, prepare: true, max_prepared: Qsql::DB::MAX_PREPARED, pooler: :auto)
        @pooler = pooler
        @options = { prepare:, max_prepared: }.freeze
        @validated = false
        @allowed_writes = normalize_grants(allowed_writes)
        @primary_config, @replica_config = QsqlRuntime.database_configuration
        size = resolve_pool_size(pool_size)
        @primary_pool = build_pool(@primary_config, size)
        @reader_pool = if QsqlRuntime.replica_enabled? && @replica_config
                         build_pool(@replica_config, size)
                       end
      end

      def writes_validated? = @validated

      def disconnect!
        @primary_pool&.disconnect!
        @reader_pool&.disconnect!
        nil
      end

      def validate_allowed_writes!
        return @validated = true if @allowed_writes.empty?

        queries = Qsql::LOCK.synchronize do
          Qsql.queries.each_with_object({}) do |query, named|
            name = query.name
            named[name] = query if name
          rescue Qsql::DefinitionError
            next
          end
        end
        bad = @allowed_writes.filter_map do |label|
          problem = allowed_write_problem(label, queries)
          "  #{label.inspect}: #{problem}" if problem
        end
        @validated = bad.empty?
        unless @validated
          raise Qsql::DefinitionError, "Invalid config.qsql.allowed_writes; list exact labels of write queries or variants:\n#{bad.join("\n")}"
        end
        true
      end

      def with(connection_owner: nil, allowed_writes: nil)
        pool = current_pool
        unless allowed_writes.nil?
          raise Qsql::Error, 'allowed_writes requires a validated writer pool' if pool.equal?(@reader_pool)

          scope = normalize_scope(allowed_writes)
        end
        pool.with do |db|
          bind_policy(db, pool)
          if scope
            db.policy.with_scope(scope) { yield db }
          else
            yield db
          end
        end
      end

      # Rails-style transaction API used by existing app/lib callers:
      #   Qsql.source.transaction(connection_owner: X, requires_new: true) { |db, tx| }
      # Top-level uses the qsql connection transaction. Nested requires_new uses
      # a PostgreSQL savepoint and joins the outer transaction on success.
      def transaction(connection_owner: nil, requires_new: false, isolation: nil)
        pool = current_pool
        pool.with do |db|
          bind_policy(db, pool)
          run_transaction(db, requires_new:, isolation:) { |tx| yield db, tx }
        end
      rescue Mastodon::Persistence::Rollback
        # Match ActiveRecord's transaction API: Rollback is a silent rollback,
        # not an error. Standalone transactions have no Active Record wrapper.
        nil
      end

      def transaction_open?
        state = Thread.current[TX_KEY]
        !state.nil? && state[:depth].positive?
      end

      private

      def run_transaction(db, requires_new:, isolation:)
        state = Thread.current[TX_KEY]
        if state && state[:db].equal?(db)
          if requires_new
            raise ArgumentError, 'isolation is not supported on nested transactions' unless isolation.nil?

            state[:depth] += 1
            state[:savepoint] += 1
            savepoint = "qsql_sp_#{state[:savepoint]}"
            parent = state[:transaction]
            local = Transaction.new
            state[:transaction] = local
            restored = false
            db.pg.exec("SAVEPOINT #{savepoint}").clear
            begin
              value = yield local
              db.pg.exec("RELEASE SAVEPOINT #{savepoint}").clear
              parent.merge!(local)
              value
            rescue Exception
              begin
                # Ruby failures leave PostgreSQL in a valid transaction, but the
                # inner writes must still be undone before the caller can rescue.
                if [PG::PQTRANS_INTRANS, PG::PQTRANS_INERROR].include?(db.pg.transaction_status)
                  db.pg.exec("ROLLBACK TO SAVEPOINT #{savepoint}").clear
                end
                db.pg.exec("RELEASE SAVEPOINT #{savepoint}").clear if db.pg.transaction_status == PG::PQTRANS_INTRANS
              rescue PG::Error
                # Preserve the original exception; the connection will be retired by qsql on a broken frontend.
              end
              state[:transaction] = parent
              state[:depth] -= 1
              restored = true
              local.rollback!
              raise
            ensure
              unless restored
                state[:transaction] = parent
                state[:depth] -= 1
              end
            end
          else
            yield state[:transaction]
          end
        else
          outer_transaction(db, isolation) { |tx| yield tx }
        end
      end

      def outer_transaction(db, isolation)
        tx = Transaction.new
        previous = Thread.current[TX_KEY]
        Thread.current[TX_KEY] = { db:, transaction: tx, depth: 1, savepoint: 0 }
        phase = :writing
        begin
          value = db.transaction do
            apply_isolation(db, isolation) if isolation
            result = yield tx
            phase = :committing
            result
          end
          phase = :committed
        ensure
          Thread.current[TX_KEY] = previous
          if phase == :committing && !commit_rejected?($!)
            # A lost COMMIT reply proves neither outcome. Do not run either
            # callback list (in particular, do not refund a posted quote).
            tx.discard!
            db.retire!
          elsif phase != :committed
            tx.rollback!
          end
        end
        tx.commit!
        value
      end

      def commit_rejected?(error)
        return true if error.is_a?(Qsql::TransactionRolledBack)

        # qsql preserves PostgreSQL's original error as the translated cause.
        pg_error = error.is_a?(PG::Error) ? error : error&.cause
        return false unless pg_error.is_a?(PG::Error) && pg_error.result

        result = pg_error.result
        code = result.error_field(PG::PG_DIAG_SQLSTATE)
        result.error_field(PG::PG_DIAG_SEVERITY_NONLOCALIZED) == 'ERROR' && code && !code.start_with?('08') && code != '40003'
      end

      def apply_isolation(db, isolation)
        level = { read_uncommitted: 'READ UNCOMMITTED', read_committed: 'READ COMMITTED',
                  repeatable_read: 'REPEATABLE READ', serializable: 'SERIALIZABLE' }[isolation.to_sym]
        raise ArgumentError, "unsupported transaction isolation #{isolation.inspect}" unless level

        db.pg.exec("SET TRANSACTION ISOLATION LEVEL #{level}").clear
      end

      # Pool#with returns the same handle on re-entry, but a different one
      # for each concurrent checkout. Keep mutable lease state on that handle,
      # not on the application-wide source or pool.
      def bind_policy(db, pool)
        db.policy ||= Policy.new(self, pool.equal?(@reader_pool) ? Set.new.freeze : @allowed_writes)
      end

      def current_pool
        return @primary_pool unless QsqlRuntime.current_role == :reading
        return @reader_pool if @reader_pool
        raise Qsql::Error, 'read replica role requested but no replica pool is configured' if QsqlRuntime.replica_enabled?

        @primary_pool
      end

      def normalize_grants(labels)
        list = labels.nil? ? [] : labels
        raise ArgumentError, 'config.qsql.allowed_writes must be an Array of exact query labels' unless list.is_a?(Array)

        list.map { |label| -String(label) }.to_set.freeze
      end

      def normalize_scope(labels)
        labels.is_a?(Array) or raise ArgumentError, 'allowed_writes: must be an Array of exact query labels'
        labels.map do |label|
          raise ArgumentError, "allowed_writes: #{label.inspect} is not in config.qsql.allowed_writes" unless label.instance_of?(String) && @allowed_writes.include?(label)

          -label
        end.freeze
      end

      def resolve_pool_size(explicit)
        size = explicit || @primary_config['pool'] || ENV['DB_POOL'] || ENV['MAX_THREADS'] || 5
        size = Integer(size, exception: false)
        size && size.positive? ? size : 5
      end

      def build_pool(config, size)
        timeout = config['timeout'] ? config['timeout'].to_f / 1000.0 : 5.0
        Qsql::Pool.new(size:, checkout_timeout: timeout, pooler: @pooler, **@options) do
          connect(config)
        end
      end

      def connect(config)
        params = QsqlRuntime.libpq_params(config)
        unless params[:dbname]
          raise PG::ConnectionBad, "qsql runtime database configuration is missing a database name for #{Rails.env}"
        end

        pg = PG::Connection.connect(params)
        apply_session(pg, config)
        pg
      rescue Exception
        pg&.finish unless pg&.finished?
        raise
      end

      def apply_session(pg, config)
        settings = {
          'client_min_messages' => config['min_messages'] || 'warning',
          'standard_conforming_strings' => 'on',
          'intervalstyle' => 'iso_8601',
          'timezone' => 'UTC',
          'search_path' => config['schema_search_path'] || config['schema_order'],
        }
        (config['variables'] || {}).each { |key, value| settings[key.to_s.downcase] = value }
        encoding = config['encoding']
        settings['client_encoding'] = 'UTF8' if encoding && !encoding.to_s.empty?
        keys = []
        values = []
        settings.each do |key, value|
          next if value.nil?

          keys << key
          values << value.to_s
        end
        return if keys.empty?

        pg.exec_params(
          'SELECT set_config(k, v, false) FROM unnest($1::text[], $2::text[]) AS s(k, v)',
          [PG::TextEncoder::Array.new.encode(keys), PG::TextEncoder::Array.new.encode(values)]
        ).clear
      end

      def allowed_write_problem(label, queries)
        base, parts = label.match(/\A([^\[\]]+)(?:\[([^\[\]]+)\])?\z/)&.captures
        return 'bad variant syntax; use Namespace::Query[part,...]' unless base

        query = queries[base]
        unless query
          if defined?(DidYouMean::SpellChecker)
            suggestion = DidYouMean::SpellChecker.new(dictionary: queries.keys).correct(base).first
          end
          return "unknown query label; did you mean #{suggestion.inspect}?" if suggestion
          return "unknown query label; check the query's namespace and that its file is loaded"
        end
        statement = query
        if parts
          begin
            statement = query.variant(*parts.split(',', -1).map { |part| part.strip.to_sym })
          rescue Qsql::DefinitionError => error
            return "bad variant; #{error.message}"
          end
          return "use the exact variant label #{statement.label.inspect}" unless label == statement.label
        end
        body, = Qsql::SQL.number_binds(query.sql_for(statement.parts))
        'not a write query; remove it from the allowlist' unless Qsql::SQL.write_reason(body)
        nil
      rescue Qsql::DefinitionError => error
        error.message
      end
    end
  end
end
