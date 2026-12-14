# frozen_string_literal: true

unless Doorkeeper::Application.where(superapp: true).first
  Doorkeeper::Application.create!(
    {
      name: 'Web',
      redirect_uri: Doorkeeper.configuration.native_redirect_uri,
      scopes: 'read write follow push',
      superapp: true,
    }
  )
end
