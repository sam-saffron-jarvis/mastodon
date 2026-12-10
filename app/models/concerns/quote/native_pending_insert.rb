# frozen_string_literal: true

module Quote::NativePendingInsert
  extend ActiveSupport::Concern

  module PendingValues; end

  ID_COLUMNS = %w(account_id quoted_account_id quoted_status_id status_id).freeze
  TIME_COLUMNS = %w(created_at updated_at).freeze
  FIXED_COLUMNS = { 'activity_uri' => nil, 'approval_uri' => nil, 'legacy' => false, 'state' => 0 }.freeze
  COLUMNS = (ID_COLUMNS + TIME_COLUMNS + FIXED_COLUMNS.keys).sort.freeze
  private_constant :PendingValues, :ID_COLUMNS, :TIME_COLUMNS, :FIXED_COLUMNS, :COLUMNS

  class_methods do
    def _insert_record(connection, values, returning)
      return super unless values.is_a?(PendingValues) && returning == ['id'] && table_name == 'quotes'
      return super unless connection.transaction_open? && connection_pool.equal?(Status.connection_pool) && connection_pool.active_connection.equal?(connection)
      binds = pending_quote_insert_binds(values)
      return super unless binds

      insert_pending_quote(connection, binds)
    end

    def native_pending_insert_schema?
      column_names.sort == (COLUMNS + ['id']).sort
    end

    private

    # Default belongs-to autosave can leave a new, invalid status without an
    # id. The sidecar must surface the same NOT NULL error as Quote.create.
    def pending_quote_insert_binds(values, allow_missing_status: false)
      return unless values.keys.sort == COLUMNS && FIXED_COLUMNS.all? { |name, value| values[name].value_for_database == value }

      binds = (ID_COLUMNS + TIME_COLUMNS).to_h { |name| [name.to_sym, values[name].value_for_database] }
      return unless ID_COLUMNS.all? { |name| binds[name.to_sym].is_a?(Integer) || (allow_missing_status && name == 'status_id' && binds[:status_id].nil?) }
      return unless TIME_COLUMNS.all? { |name| binds[name.to_sym].is_a?(Time) }

      TIME_COLUMNS.each { |name| binds[name.to_sym] = binds[name.to_sym].getutc.floor(6) }
      binds
    end

    def insert_pending_quote(connection, binds)
      # Quote.create still owns validation, status autosave and the commit.
      # This leaf statement can neither save the status nor retry the quote.
      statement = NativeStatusCreationQueries::InsertPendingQuote
      id = connection_pool.with_connection(prevent_permanent_checkout: true) do
        Qsql.source.with(connection_owner: self) { |db| statement.call(db, **binds) }
      end
      [id]
    rescue PG::Error => e
      raise connection.send(:translate_exception_class, e, statement.variant.sql, [])
    end
  end

  private

  def attributes_with_values(attribute_names)
    super.tap do |values|
      next unless instance_of?(Quote) && new_record?

      # Inspect the assigned inverse only. Never find either status here.
      parent = association(:status).target
      values.extend(PendingValues) if parent.instance_of?(Status) && parent.native_quote_status_insert?
    end
  end
end
