# frozen_string_literal: true

# Compatibility for plain ActiveModel records that need the ActiveRecord
# `Model.current_transaction` contract (.open?, .after_commit, .after_rollback)
# while all writes run through the explicit qsql transaction source.
module PlainModelTransaction
  class NullTransaction
    def state = nil
    def closed? = true
    def open? = false
    def joinable? = false
    def before_commit(&block) = block&.call
    def after_commit(*_args, **_options, &block) = block&.call
    def after_rollback(*_args, **_options) = nil
  end

  class ActiveTransaction
    def initialize(state)
      @state = state
    end

    def open? = @state[:depth].to_i.positive?
    def closed? = !open?
    def joinable? = open?

    def before_commit(&block) = open? ? transaction.before_commit(&block) : block&.call

    def after_commit(*args, **options, &block)
      return transaction.after_commit(*args, **options, &block) if transaction.respond_to?(:after_commit)

      block&.call
    end

    def after_rollback(*args, **options, &block)
      return unless open?

      transaction.after_rollback(*args, **options, &block) if transaction.respond_to?(:after_rollback)
    end

    private

    def transaction
      @state[:transaction]
    end
  end

  NULL_TRANSACTION = NullTransaction.new

  # Kaminari extends ActiveRecord classes with per-model pagination defaults.
  # Plain models keep the same two class-level hooks for admin pages.
  def paginates_per(value = nil)
    if value.nil?
      @paginates_per
    else
      @paginates_per = value
    end
  end

  def default_per_page
    @paginates_per || (defined?(Kaminari) ? Kaminari.config.default_per_page : 40)
  end

  # ActiveModel builds its typed defaults lazily. Resolve the declared schema
  # during metadata warmup, without asking an ORM to introspect the table.
  def load_schema
    attribute_types
  end

  def current_transaction
    if defined?(Mastodon::QsqlRuntime) && Mastodon::QsqlRuntime.respond_to?(:current_transaction) && Mastodon::QsqlRuntime.ar_free?
      Mastodon::QsqlRuntime.current_transaction
    elsif defined?(ActiveRecord::Base)
      ActiveRecord::Base.current_transaction
    else
      NULL_TRANSACTION
    end
  end

  # Keep the legacy native guard calls working without advertising
  # connection_pool through respond_to?: plain models use qsql, and shared
  # Rails-only fast paths must remain disabled for them.
  def method_missing(name, *args, **kwargs, &block)
    if name == :connection_pool && args.empty? && kwargs.empty? && !block
      return nil if defined?(Mastodon::QsqlRuntime) && Mastodon::QsqlRuntime.ar_free?

      ActiveRecord::Base.connection_pool if defined?(ActiveRecord::Base) && ActiveRecord::Base.respond_to?(:connection_pool)
    else
      super
    end
  end

  def with_connection(**_options)
    if defined?(Mastodon::QsqlRuntime) && Mastodon::QsqlRuntime.respond_to?(:connection) && Mastodon::QsqlRuntime.ar_free?
      yield Mastodon::QsqlRuntime.connection
    elsif defined?(ActiveRecord::Base) && ActiveRecord::Base.respond_to?(:connection_pool)
      ActiveRecord::Base.connection_pool.with_connection(**_options) { |connection| yield connection }
    else
      yield nil
    end
  end

  def current_shard
    if defined?(ActiveRecord::Base) && !(defined?(Mastodon::QsqlRuntime) && Mastodon::QsqlRuntime.ar_free?)
      ActiveRecord::Base.current_shard
    else
      :default
    end
  end

  def current_role
    if defined?(ActiveRecord::Base) && !(defined?(Mastodon::QsqlRuntime) && Mastodon::QsqlRuntime.ar_free?)
      ActiveRecord::Base.current_role
    elsif defined?(Mastodon::QsqlRuntime)
      Mastodon::QsqlRuntime.current_role
    else
      :writing
    end
  end

  def current_preventing_writes
    if defined?(ActiveRecord::Base) && !(defined?(Mastodon::QsqlRuntime) && Mastodon::QsqlRuntime.ar_free?)
      ActiveRecord::Base.current_preventing_writes
    elsif defined?(Mastodon::QsqlRuntime)
      Mastodon::QsqlRuntime.current_role == :reading
    else
      false
    end
  end
end
