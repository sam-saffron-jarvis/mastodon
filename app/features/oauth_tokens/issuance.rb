# frozen_string_literal: true

module OAuthTokens::Issuance
  # The generation hook receives the assigned creation time plus the same
  # application, scopes and custom attributes as Doorkeeper's model hook.
  def self.generate_access_secret(token)
    generator.generate(generator_attributes(token))
  end

  def self.generator_attributes(token)
    {
      resource_owner_id: token.resource_owner_id,
      scopes: token.scopes,
      application: token.application,
      expires_in: token.expires_in,
      created_at: token.created_at,
    }.tap do |attributes|
      Doorkeeper.config.custom_access_token_attributes.each do |name|
        attributes[name] = token.public_send(name) if token.respond_to?(name)
      end
    end
  end
  private_class_method :generator_attributes

  def self.generator
    name = Doorkeeper.config.access_token_generator
    generator = name.constantize
    return generator if generator.respond_to?(:generate)

    raise Doorkeeper::Errors::UnableToGenerateToken, "#{generator} does not respond to `.generate`."
  rescue NameError
    raise Doorkeeper::Errors::TokenGeneratorNotFound, "#{name} not found"
  end
  private_class_method :generator
end
