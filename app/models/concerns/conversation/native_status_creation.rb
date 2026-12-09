# frozen_string_literal: true

module Conversation::NativeStatusCreation
  extend ActiveSupport::Concern

  module RootValues; end
  module ParentValues; end
  private_constant :RootValues, :ParentValues

  NEW_COLUMNS = %w(created_at parent_account_id parent_status_id updated_at uri).freeze
  PARENT_COLUMNS = %w(parent_account_id parent_status_id).freeze
  private_constant :NEW_COLUMNS, :PARENT_COLUMNS

  class_methods do
    def _insert_record(connection, values, returning)
      return super unless values.is_a?(RootValues) && returning == ['id'] && connection.transaction_open? && connection_pool.active_connection.equal?(connection)
      return super unless values.keys.sort == NEW_COLUMNS && %w(uri parent_account_id parent_status_id).all? { |name| values[name].value.nil? }

      id = execute_status_creation_write(connection, NativeStatusCreationQueries::InsertRootConversation.variant,
                                         created_at: conversation_timestamp(values['created_at']), updated_at: conversation_timestamp(values['updated_at']))
      [id]
    end

    def _update_record(values, constraints)
      return super unless values.is_a?(ParentValues) && constraints.keys == ['id'] && constraints['id'].present? && current_scope.nil? && !default_scopes?
      keys = values.keys.sort
      return super unless keys == PARENT_COLUMNS || keys == PARENT_COLUMNS + ['updated_at']

      connection = connection_pool.active_connection
      return super unless connection&.transaction_open?

      statement = NativeStatusCreationQueries::LinkRootConversation
      binds = { id: constraints['id'], parent_account_id: values['parent_account_id'].value_for_database, parent_status_id: values['parent_status_id'].value_for_database }
      if values.key?('updated_at')
        binds[:updated_at] = conversation_timestamp(values['updated_at'])
        statement = statement.variant(:timestamp)
      else
        statement = statement.variant
      end
      execute_status_creation_write(connection, statement, **binds)
    end

    private

    def conversation_timestamp(attribute)
      attribute.value_for_database&.getutc&.floor(6)
    end

    def execute_status_creation_write(connection, statement, **binds)
      connection_pool.with_connection(prevent_permanent_checkout: true) do
        Qsql.source.with(connection_owner: self) { |db| statement.call(db, **binds) }
      end
    rescue PG::Error => e
      raise connection.send(:translate_exception_class, e, statement.sql, [])
    end
  end

  attr_writer :native_root_insert

  def native_root_insert?
    @native_root_insert == true
  end

  def link_native_root!(status)
    @native_root_link = true
    update!(parent_status: status, parent_account: status.account)
  ensure
    @native_root_link = @native_root_insert = false
  end

  private

  def attributes_with_values(attribute_names)
    super.tap do |values|
      next unless instance_of?(Conversation)

      values.extend(RootValues) if @native_root_insert && new_record?
      values.extend(ParentValues) if @native_root_link && persisted?
    end
  end
end
