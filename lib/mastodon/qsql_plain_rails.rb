# frozen_string_literal: true

module Mastodon
  # Integration that lets the pinned qsql gem's Rails helpers (hydrate, project,
  # instantiate) work with plain AR-free model classes in QSQL_AR_FREE=1 mode.
  # Plain models expose `.instantiate(hash)` and use explicit qsql queries;
  # nothing here emulates Active Record relations, schemas or connections.
  module QsqlPlainRails
    module_function

    def install!
      return if @installed

      @installed = true
      Qsql::Rails.singleton_class.prepend(InstantiatePatch)
      row_projection = find_wrapper(:RowProjection)
      hydration = find_wrapper(:Hydration)
      raise Qsql::Error, 'qsql Rails hydration classes are unavailable' unless row_projection && hydration

      row_projection.prepend(RowProjectionPatch)
      hydration.prepend(HydrationPatch)
      self
    end

    def find_wrapper(name)
      Qsql::Rails.const_get(name, false)
    rescue NameError
      # Hydration/RowProjection are private constants. Recover the class from
      # any already-declared query wrapper instance.
      Qsql.queries.each do |query|
        query.known_statements.each do |statement|
          (statement.hydrations || []).each do |hydration|
            return hydration.class if hydration.class.name&.split('::')&.last == name.to_s
          end
        end
      end
      nil
    end

    def resolve_model(reference)
      model = reference.is_a?(Class) ? reference : Object.const_get(reference.to_s)
      unless model.respond_to?(:instantiate)
        raise ArgumentError, "#{model}: AR-free qsql hydration requires a plain model with .instantiate(hash)"
      end
      model
    end

    def instantiate_row(model, row, columns = nil)
      raise ArgumentError, 'expected a qsql row from a one/many query' unless row.is_a?(Qsql::Row)

      model = resolve_model(model)
      attributes = if columns
                     columns.to_h do |name, source|
                       [name.to_sym, row_value(row, source)]
                     end
                   else
                     row.to_h
                   end
      model.instantiate(attributes)
    end

    def row_value(row, source)
      column = source.to_s
      unless row.class.respond_to?(:column_names) && row.class.column_names.include?(column)
        raise ArgumentError, "row column #{source.inspect} is missing from #{row.class}'s SELECT"
      end

      row.instance_variable_get(:"@#{column}")
    end

    module InstantiatePatch
      def instantiate(model, row, columns: nil)
        Mastodon::QsqlPlainRails.instantiate_row(model, row, columns)
      end
    end

    module RowProjectionPatch
      def prepare!(db = nil)
        @statement.compile!(db) if db
        @statement.fail!('compile the query or pass a qsql database to prepare!(db)') unless @statement.compiled?
        details = qsql_hydration_details
        Mastodon::QsqlPlainRails.resolve_model(details[:model_name])
        @ar_free_prepared = true
        self
      end

      def prepared? = @ar_free_prepared == true

      def transform_values!(rows)
        raise ArgumentError, 'expected a keyed qsql result' unless Hash === rows
        return rows if rows.empty?

        details = qsql_hydration_details
        @statement.fail!('row projection metadata is not prepared; call prepare! at boot') unless @ar_free_prepared
        model = Mastodon::QsqlPlainRails.resolve_model(details[:model_name])
        row_class = details[:source].row_class
        rows.transform_values! do |row|
          unless row_class === row
            raise ArgumentError, "expected a qsql row from #{details[:source].query.name}"
          end

          Mastodon::QsqlPlainRails.instantiate_row(model, row, details[:columns])
        end
      end
    end

    module HydrationPatch
      def prepare!(db = nil)
        @source.compile!(db) if db
        details = qsql_hydration_details
        unless details[:associations].empty?
          @statement.fail!('AR-free qsql hydration supports unkeyed queries without associations; use a plain projection')
        end
        source = details[:source]
        unless Qsql::Statement === source && %i[many one].include?(source.query.arity) && !source.query.keyed
          @statement.fail!('hydration requires an unkeyed one or many query')
        end
        unless source.compiled?
          @statement.fail!('compile the query or pass a qsql database to hydration.prepare!(db)')
        end
        Mastodon::QsqlPlainRails.resolve_model(details[:model_name])
        @ar_free_prepared = true
        self
      end

      def prepared? = @ar_free_prepared == true

      def call(...)
        details = qsql_hydration_details
        @statement.fail!('hydration metadata is not prepared; call Qsql::Rails.prepare_hydrations! at boot or prepare!(db) explicitly') unless @ar_free_prepared
        model = Mastodon::QsqlPlainRails.resolve_model(details[:model_name])
        source = details[:source]
        rows = source.call(...)
        if details[:source].query.arity == :many
          rows.map { |row| Mastodon::QsqlPlainRails.instantiate_row(model, row, details[:columns]) }
        elsif rows
          Mastodon::QsqlPlainRails.instantiate_row(model, rows, details[:columns])
        end
      end
    end
  end
end
