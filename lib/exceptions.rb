# frozen_string_literal: true

module Mastodon
  class Error < StandardError; end
  class NotPermittedError < Error; end
  class ValidationError < Error; end
  class HostValidationError < ValidationError; end
  class LengthValidationError < ValidationError; end
  class DimensionsValidationError < ValidationError; end
  class StreamValidationError < ValidationError; end
  class RaceConditionError < Error; end
  class RateLimitExceededError < Error; end
  class InvalidParameterError < Error; end
  class SignatureVerificationError < Error; end
  class MalformedHeaderError < Error; end
  class RecursionLimitExceededError < Error; end
  class InvalidJsonLdError < Error; end

  class UnexpectedResponseError < Error
    attr_reader :response

    def initialize(response = nil)
      @response = response

      if response.respond_to? :uri
        super("#{response.uri} returned code #{response.code}")
      else
        super
      end
    end
  end

  class PrivateNetworkAddressError < HostValidationError
    attr_reader :host

    def initialize(host)
      @host = host
      super()
    end
  end

  HTTP_CONNECTION_ERRORS = [
    HTTP::ConnectionError,
    HTTP::Error,
    HTTP::TimeoutError,
    OpenSSL::SSL::SSLError,
  ].freeze

  # App-owned persistence exception boundary. Runtime code raises and rescues
  # these constants; the QSQL runtime translates PostgreSQL errors into them in
  # every mode. AR-free mode defines standalone classes so the runtime does not
  # need the Active Record library. Rails/test mode aliases the real Active Record
  # classes so existing application/tooling rescues and RSpec expectations keep
  # their stock behavior without a fake Active Record namespace.
  module Persistence
    if ENV['QSQL_AR_FREE'] == '1' || !defined?(ActiveRecord::ActiveRecordError)
      class Error < StandardError; end

      class RecordNotFound < Error
        attr_reader :model, :primary_key, :id

        def initialize(message = nil, model = nil, primary_key = nil, id = nil)
          @primary_key = primary_key
          @model = model
          @id = id
          super(message)
        end
      end

      class RecordInvalid < Error
        attr_reader :record

        def initialize(record = nil)
          @record = record
          if record
            errors = record.errors.full_messages.join(', ')
            scope = record.class.respond_to?(:i18n_scope) ? record.class.i18n_scope : :activerecord
            message = if defined?(I18n)
                        I18n.t(:"#{scope}.errors.messages.record_invalid", errors: errors, default: :'errors.messages.record_invalid')
                      else
                        "Validation failed: #{errors}"
                      end
          else
            message = 'Record invalid'
          end
          super(message)
        end
      end

      class StatementInvalid < Error
        attr_reader :sql, :binds, :connection_pool

        def initialize(message = nil, sql: nil, binds: nil, connection_pool: nil)
          @sql = sql
          @binds = binds
          @connection_pool = connection_pool
          super(message || $!&.message)
        end

        def set_query(sql, binds)
          unless @sql
            @sql = sql
            @binds = binds
          end
          self
        end
      end

      class ConnectionNotEstablished < Error
        attr_reader :connection_pool

        def initialize(message = nil, connection_pool: nil)
          @connection_pool = connection_pool
          super(message)
        end
      end

      class ConnectionFailed < StatementInvalid; end
      class RecordNotUnique < StatementInvalid; end
      class InvalidForeignKey < StatementInvalid; end
      class NotNullViolation < StatementInvalid; end
      class CheckViolation < StatementInvalid; end
      class ExclusionViolation < StatementInvalid; end
      class ValueTooLong < StatementInvalid; end
      class RangeError < StatementInvalid; end
      class SerializationFailure < StatementInvalid; end
      class Deadlocked < StatementInvalid; end
      class QueryCanceled < StatementInvalid; end
      class ReadOnlyError < Error; end
      class Rollback < Error; end

      class RecordNotSaved < Error
        attr_reader :record

        def initialize(message = nil, record = nil)
          @record = record
          super(message)
        end
      end

      class RecordNotDestroyed < Error
        attr_reader :record

        def initialize(message = nil, record = nil)
          @record = record
          super(message)
        end
      end

      class StaleObjectError < Error
        attr_reader :record, :attempted_action

        def initialize(record = nil, attempted_action = nil)
          if record && attempted_action
            @record = record
            @attempted_action = attempted_action
            super("Attempted to #{attempted_action} a stale object: #{record.class.name}.")
          else
            super('Stale object error.')
          end
        end
      end

      class UnknownPrimaryKey < Error
        attr_reader :model

        def initialize(model = nil, description = nil)
          if model
            message = "Unknown primary key for table #{model.table_name} in model #{model}."
            message += "\n#{description}" if description
            @model = model
            super(message)
          else
            super('Unknown primary key.')
          end
        end
      end

      class MultiparameterAssignmentErrors < Error
        attr_reader :errors

        def initialize(errors = nil)
          @errors = errors
        end
      end

      class AssociationTypeMismatch < Error; end
    else
      Error = ActiveRecord::ActiveRecordError
      RecordNotFound = ActiveRecord::RecordNotFound
      RecordInvalid = ActiveRecord::RecordInvalid
      RecordNotSaved = ActiveRecord::RecordNotSaved
      RecordNotDestroyed = ActiveRecord::RecordNotDestroyed
      RecordNotUnique = ActiveRecord::RecordNotUnique
      InvalidForeignKey = ActiveRecord::InvalidForeignKey
      NotNullViolation = ActiveRecord::NotNullViolation
      CheckViolation = ActiveRecord::CheckViolation
      ExclusionViolation = ActiveRecord::ExclusionViolation
      ValueTooLong = ActiveRecord::ValueTooLong
      RangeError = ActiveRecord::RangeError
      StatementInvalid = ActiveRecord::StatementInvalid
      ReadOnlyError = ActiveRecord::ReadOnlyError
      ConnectionNotEstablished = ActiveRecord::ConnectionNotEstablished
      ConnectionFailed = ActiveRecord::ConnectionFailed
      SerializationFailure = ActiveRecord::SerializationFailure
      Deadlocked = ActiveRecord::Deadlocked
      QueryCanceled = ActiveRecord::QueryCanceled
      Rollback = ActiveRecord::Rollback
      StaleObjectError = ActiveRecord::StaleObjectError
      UnknownPrimaryKey = ActiveRecord::UnknownPrimaryKey
      MultiparameterAssignmentErrors = ActiveRecord::MultiparameterAssignmentErrors
      AssociationTypeMismatch = ActiveRecord::AssociationTypeMismatch
    end

    module_function

    # Raw PG errors can also escape a transaction boundary, outside the
    # statement translator. Preserve the original cause for constraint checks,
    # and never recast unknown or connection errors as a failed statement.
    def with_pg_errors(translate_cancellation: true)
      yield
    rescue PG::Error => e
      raise_pg_error(e, translate_cancellation:)
    end

    def raise_pg_error(error, translate_cancellation: true)
      klass = mapped_pg_class(error)
      raise error unless klass && (translate_cancellation || klass != QueryCanceled)

      raise klass, "#{error.class}: #{error.message}"
    end

    def mapped_pg_class(error)
      case error
      when PG::UniqueViolation then RecordNotUnique
      when PG::ForeignKeyViolation then InvalidForeignKey
      when PG::NotNullViolation then NotNullViolation
      when PG::CheckViolation then CheckViolation
      when PG::ExclusionViolation then ExclusionViolation
      when PG::StringDataRightTruncation then ValueTooLong
      when PG::NumericValueOutOfRange then RangeError
      when PG::TRSerializationFailure then SerializationFailure
      when PG::TRDeadlockDetected then Deadlocked
      when PG::QueryCanceled then QueryCanceled
      end
    end
    private_class_method :mapped_pg_class

    # Translate a PostgreSQL error into the app-owned hierarchy. Non-PG/qsql
    # errors are returned unchanged so callers preserve their own error classes.
    def translate_pg_error(error, statement = nil, params = nil)
      return error unless defined?(::PG::Error) && error.is_a?(::PG::Error)

      klass = pg_error_class(error)
      return error unless klass

      label = statement.label if statement.respond_to?(:label)
      body = ENV['QSQL_AR_FREE'] == '1' ? error.message : "#{error.class.name}: #{error.message}"
      message = label && !label.empty? ? "#{label}: #{body}" : body
      sql = statement.sql if statement.respond_to?(:sql)

      translated = if klass <= StatementInvalid
                     klass.new(message, sql: sql, binds: params)
                   else
                     klass.new(message)
                   end
      translated.set_backtrace(error.backtrace) if error.backtrace
      translated
    end

    def pg_error_class(error)
      sqlstate = if error.respond_to?(:result) && (result = error.result)
                   result.error_field(PG::PG_DIAG_SQLSTATE)
                 end

      case sqlstate
      when '25006' then return ReadOnlyError
      when '23505' then return RecordNotUnique
      when '23503' then return InvalidForeignKey
      when '23514' then return CheckViolation
      when '23P01' then return ExclusionViolation
      when '22001' then return ValueTooLong
      when '22003' then return RangeError
      when '23502' then return NotNullViolation
      when '40001' then return SerializationFailure
      when '40P01' then return Deadlocked
      when '57014' then return QueryCanceled
      end

      mapped = mapped_pg_class(error)
      return mapped if mapped

      if pg_error_is?(error, :ReadOnlySqlTransaction)
        ReadOnlyError
      elsif pg_error_is?(error, :SerializationFailure)
        SerializationFailure
      elsif pg_error_is?(error, :ConnectionBad)
        error.message.to_s.end_with?("\n") ? ConnectionFailed : ConnectionNotEstablished
      elsif pg_error_is?(error, :ProtocolViolation)
        ConnectionNotEstablished
      else
        StatementInvalid
      end
    end

    def pg_error_is?(error, name)
      ::PG.const_defined?(name, false) && error.is_a?(::PG.const_get(name, false))
    end
  end
end
