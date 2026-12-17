# frozen_string_literal: true

module UserRegistration::LdapSignIn
  class << self
    def authenticate(model, email:, password:)
      ldap   = Net::LDAP.new(ldap_options)
      filter = format(Devise.ldap_search_filter, uid: Devise.ldap_uid, mail: Devise.ldap_mail, email: Net::LDAP::Filter.escape(email))

      if (user_info = ldap.bind_as(base: Devise.ldap_base, filter: filter, password:))
        find_or_provision(model, user_info.first)
      end
    end

    def ldap_options
      opts = {
        host: Devise.ldap_host,
        port: Devise.ldap_port,
        base: Devise.ldap_base,

        auth: {
          method: :simple,
          username: Devise.ldap_bind_dn,
          password: Devise.ldap_password,
        },

        connect_timeout: 10,
      }

      if [:simple_tls, :start_tls].include?(Devise.ldap_method)
        opts[:encryption] = {
          method: Devise.ldap_method,
          tls_options: OpenSSL::SSL::SSLContext::DEFAULT_PARAMS.dup.tap { |options| options[:verify_mode] = OpenSSL::SSL::VERIFY_NONE if Devise.ldap_tls_no_verify },
        }
      end

      opts
    end

    private

    def find_or_provision(model, attributes)
      username = attributes[Devise.ldap_uid.to_sym].first
      if Devise.ldap_uid_conversion_enabled
        keys = Regexp.union(Devise.ldap_uid_conversion_search.chars)
        username = username.gsub(keys, Devise.ldap_uid_conversion_replace)
      end

      row = model.read { |db| UserRegistration::Queries::FindForLdapUsername.call(db, username:) }
      return model.instantiate(row.user_attributes) if row

      model.new(
        email: attributes[Devise.ldap_mail.to_sym].first,
        agreement: true,
        account_attributes: { username: },
        external: true,
        confirmed_at: Time.now.utc
      ).tap(&:save!)
    end
  end
end
