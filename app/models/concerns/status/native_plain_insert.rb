# frozen_string_literal: true

module Status::NativePlainInsert
  extend ActiveSupport::Concern

  module PlainValues; end

  module StandalonePollBuildScope
    private

    def scope_for_create
      return super unless owner.new_record? && owner.id.nil? && !reflection.has_scope? && !klass.current_scope && !klass.default_scopes?

      # For the fresh, unscoped has-one, this is the only value Rails' scope
      # would supply. Building that scope needs an alias tracker and a checkout.
      { 'status_id' => nil }
    end
  end
  private_constant :PlainValues, :StandalonePollBuildScope

  BIND_COLUMNS = %w(account_id application_id conversation_id created_at updated_at language
                    quote_approval_policy sensitive spoiler_text text visibility).freeze
  # Rails supplies the full attribute set. Only use the fixed statement if
  # the remaining columns are exactly those of a plain local status.
  FIXED_COLUMNS = {
    'deleted_at' => nil, 'edited_at' => nil, 'fetched_replies_at' => nil,
    'in_reply_to_account_id' => nil, 'in_reply_to_id' => nil, 'local' => true,
    'ordered_media_attachment_ids' => [], 'poll_id' => nil, 'reblog_of_id' => nil,
    'reply' => false, 'trendable' => nil, 'uri' => nil, 'url' => nil,
  }.freeze
  private_constant :BIND_COLUMNS, :FIXED_COLUMNS

  class_methods do
    def native_plain_insert_schema?
      column_names.sort == (BIND_COLUMNS + FIXED_COLUMNS.keys + ['id']).sort
    end

    def _insert_record(connection, values, returning)
      return super unless values.is_a?(PlainValues) && returning == ['id'] && connection.transaction_open?
      return super unless connection_pool.active_connection.equal?(connection)
      return super unless plain_insert_values?(values)

      insert_plain_record(connection, values)
    end

    private

    def plain_insert_values?(values)
      values.size == BIND_COLUMNS.size + FIXED_COLUMNS.size && BIND_COLUMNS.all? { |key| values.key?(key) } &&
        FIXED_COLUMNS.all? { |key, expected| values.key?(key) && values[key].value == expected }
    end

    def insert_plain_record(connection, values)
      binds = BIND_COLUMNS.to_h { |key| [key.to_sym, values.fetch(key).value_for_database] }
      %i(created_at updated_at).each { |key| binds[key] = binds[key]&.getutc&.floor(6) }

      # Use the save's current lease without pinning it beyond the caller's
      # checkout. Rails still owns RETURNING and every create callback.
      id = connection_pool.with_connection(prevent_permanent_checkout: true) do
        Qsql.source.with(connection_owner: self) { |db| NativeStatusCreationQueries::InsertPlainStatus.call(db, **binds) }
      end
      [id]
    rescue PG::Error => e
      raise connection.send(:translate_exception_class, e, NativeStatusCreationQueries::InsertPlainStatus.variant.sql, [])
    end
  end

  attr_writer :native_quote_status_insert

  def native_quote_status_insert?
    @native_quote_status_insert == true
  end

  # Keep the generated nested writer and builder, including attribute
  # coercion and inverse setup. Only the draft's build scope is specialized.
  def build_poll(...)
    association(:poll).extend(StandalonePollBuildScope) if @standalone_plain_creation
    super
  end

  private

  # The marker lives on the one attribute hash passed to the class-level
  # insert hook. In particular it does not follow any nested AR inserts.
  def attributes_with_values(attribute_names)
    super.tap do |values|
      values.extend(PlainValues) if instance_of?(Status) && (@plain_commit_with_qsql || @native_quote_status_insert) && new_record?
    end
  end
end
