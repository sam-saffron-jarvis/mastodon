# frozen_string_literal: true

if Mastodon::QsqlRuntime.ar_free?
  # AR-free runtime base. Models are plain/ActiveModel value classes that use
  # explicit qsql queries instead of Active Record relations or callbacks.
  class ApplicationRecord
    include ActiveModel::Model
    include ActiveModel::Validations

    class << self
      def update_index(_type_name, *_args, &_block); end

      # AR-free runtime transaction helper used by existing admin/form/service
      # code: delegates to the standalone qsql source (yields db, transaction).
      def transaction(requires_new: false, isolation: nil, &block)
        Qsql.source.transaction(connection_owner: self, requires_new:, isolation:, &block)
      end

      # Compatibility with the plain-model transaction/connection surface used
      # by explicit qsql repositories and services.
      def current_transaction
        Mastodon::QsqlRuntime.current_transaction
      end

      def lease_connection
        Mastodon::QsqlRuntime.connection
      end

      def with_connection(**_options)
        yield Mastodon::QsqlRuntime.connection
      end

      def run_commit_callbacks_on_first_saved_instances_in_transaction
        true
      end
    end

    def boolean_with_default(key, default_value)
      value = respond_to?(key) ? public_send(key) : nil

      if value.nil?
        default_value
      else
        value
      end
    end

    # Prevent implicit serialization in ActiveModel::Serializer or other code paths.
    def as_json(*)
      raise NotImplementedError
    end
  end
else
# frozen_string_literal: true

class ApplicationRecord < ActiveRecord::Base
  primary_abstract_class

  include Remotable

  connects_to database: { writing: :primary, reading: :replica } if DatabaseHelper.replica_enabled?

  class << self
    def update_index(_type_name, *_args, &_block)
      super if Chewy.enabled?
    end
  end

  def boolean_with_default(key, default_value)
    value = attributes[key]

    if value.nil?
      default_value
    else
      value
    end
  end

  # Prevent implicit serialization in ActiveModel::Serializer or other code paths.
  # This is a hardening step to avoid accidental leaking of attributes.
  def as_json
    raise NotImplementedError
  end
end
end
