# frozen_string_literal: true

if Rails.env.development?
  domain = ENV['LOCAL_DOMAIN'] || Rails.configuration.x.local_domain
  domain = domain.gsub(/:\d+$/, '')

  admin = Account.find_local('admin') || Account.new(username: 'admin')
  admin.save(validate: false)

  user = User.find_by(email: "admin@#{domain}") || User.new(
    email: "admin@#{domain}",
    password: 'mastodonadmin',
    password_confirmation: 'mastodonadmin',
    confirmed_at: Time.now.utc,
    role: UserRole.find_by(name: 'Owner'),
    account: admin,
    agreement: true,
    approved: true,
    bypass_registration_checks: true
  )
  user.save!
  user.approve!
end
