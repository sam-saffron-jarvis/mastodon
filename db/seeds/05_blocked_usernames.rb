# frozen_string_literal: true

%w(
  abuse
  account
  accounts
  admin
  administration
  administrator
  admins
  help
  helpdesk
  instance
  mod
  moderator
  moderators
  mods
  owner
  root
  security
  server
  staff
  support
  webmaster
).each do |str|
  next if UsernameBlock.find_by(username: str)

  UsernameBlock.create!({ username: str, exact: true })
end

%w(
  mastodon
  mastadon
).each do |str|
  next if UsernameBlock.find_by(username: str)

  UsernameBlock.create!({ username: str, exact: false })
end
