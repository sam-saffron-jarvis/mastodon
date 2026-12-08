# frozen_string_literal: true

module NativeApiAuth
  TOKEN_METHODS = %i(from_bearer_authorization from_access_token_param from_bearer_param).freeze
  TOKEN_PATTERN = %r{\A[A-Za-z0-9._~+/-]+=*\z}

  # User#role reads (and can create) the everyone role when role_id is nil;
  # the ordinary association preloader can't represent that special case.
  module PreloadedEveryoneRole
    def role
      role_id.nil? ? @native_api_auth_everyone_role : super
    end
  end
  private_constant :PreloadedEveryoneRole

  class Lookup
    attr_reader :token

    def initialize(row, load_application:)
      @row = row
      return unless row

      @token = instantiate(Doorkeeper::AccessToken, row.token_attributes)
      preload(@token, :application, instantiate(Doorkeeper::Application, row.application_attributes)) if load_application
    end

    def owner
      # Keep User.find's semantics for a nil or absent resource owner: the
      # controller already handles RecordNotFound (including app-only tokens).
      return User.find(@token.resource_owner_id) unless @row.user_attributes

      instantiate(User, @row.user_attributes).tap do |user|
        preload(user, :account, instantiate(Account, @row.account_attributes))
        role = instantiate(UserRole, @row.role_attributes)
        if user.role_id.nil? && role
          user.instance_variable_set(:@native_api_auth_everyone_role, role)
          user.extend(PreloadedEveryoneRole)
        elsif user.role_id
          preload(user, :role, role)
        end
        credentials = Array(@row.webauthn_credentials).map { |attributes| instantiate(WebauthnCredential, attributes) }
        user.association(:webauthn_credentials).target = credentials
      end
    end

    private

    def instantiate(model, attributes)
      model.instantiate(attributes.except(*model.ignored_columns)) if attributes
    end

    def preload(record, association_name, target)
      association = record.association(association_name)
      association.set_inverse_instance(target) if target
      association.target = target
    end
  end

  module_function

  def supported_configuration?
    config = Doorkeeper.configuration
    config.access_token_model == Doorkeeper::AccessToken &&
      config.application_model == Doorkeeper::Application &&
      config.access_token_methods == TOKEN_METHODS &&
      config.token_secret_strategy == Doorkeeper::SecretStoring::Plain &&
      !config.token_secret_fallback_strategy && !config.refresh_token_enabled? && !config.polymorphic_resource_owner?
  end

  def supported_connection?(load_application:)
    pool = ApplicationRecord.connection_pool
    Doorkeeper::AccessToken.connection_pool.equal?(pool) &&
      (!load_application || Doorkeeper::Application.connection_pool.equal?(pool))
  end

  def supported_token?(token)
    token.is_a?(String) && token.ascii_only? && token.bytesize <= 1024 && TOKEN_PATTERN.match?(token)
  end

  def lookup(token, load_application:)
    row = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NativeApiAuthQueries::Lookup.call(db, token:, load_application:)
    end
    Lookup.new(row, load_application:)
  end
end
