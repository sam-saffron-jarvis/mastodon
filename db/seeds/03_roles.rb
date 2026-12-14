# frozen_string_literal: true

# Pre-create base role
UserRole.everyone

# Create default roles defined in config file
default_roles = YAML.load_file(Rails.root.join('config', 'roles.yml'))

default_roles.each_value do |config|
  next if UserRole.all.any? { |role| role.name == config['name'] }

  UserRole.create!(
    {
      name: config['name'],
      position: config['position'],
      permissions_as_keys: config['permissions'],
      highlighted: true,
    }
  )
end
