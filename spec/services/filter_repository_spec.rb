# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FilterRepository do
  subject(:repository) { described_class.new(account) }

  let(:account) { Fabricate(:account) }
  let(:category) { Fabricate(:custom_filter, account:) }
  let(:status) { Fabricate(:status) }

  it 'has no association or Active Record model for a filter row' do
    expect(Account.instance_methods).not_to include(:custom_filters)
    expect(CustomFilter.ancestors).to_not include(ActiveRecord::Base)
    expect(defined?(CustomFilterKeyword)).to be_nil
    expect(defined?(CustomFilterStatus)).to be_nil
  end

  it 'accepts a status the filter owner can access' do
    expect(repository.create_status_rule!(category.id, status_id: status.id)).to have_attributes(status_id: status.id)
  end

  it 'rejects a status from a suspended account' do
    status.account.touch(:suspended_at)

    expect { repository.create_status_rule!(category.id, status_id: status.id) }
      .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Status is invalid')
  end

  it 'validates status existence, visibility, and uniqueness within each category', :aggregate_failures do
    private_status = Fabricate(:status, visibility: :private)
    other_category = Fabricate(:custom_filter, account:)
    rule = repository.create_status_rule!(category.id, status_id: status.id)
    expect(repository.create_status_rule!(other_category.id, status_id: status.id)).to have_attributes(status_id: status.id)

    expect(repository.status_rule(rule.id).status_id).to eq(status.id)
    expect { repository.create_status_rule!(category.id, status_id: status.id) }
      .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Status has already been taken')
    expect { repository.create_status_rule!(category.id, status_id: private_status.id) }
      .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Status is invalid')
    expect { repository.create_status_rule!(category.id, status_id: -1) }
      .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Status must exist')
    expect(repository.status_rules(category.id).map(&:id)).to eq([rule.id])
  end

  it 'paginates owned rules and removes only selected rows from the specified category', :aggregate_failures do
    first = repository.create_status_rule!(category.id, status_id: status.id)
    second = repository.create_status_rule!(category.id, status_id: Fabricate(:status).id)
    other_category = Fabricate(:custom_filter, account:)
    outside = repository.create_status_rule!(other_category.id, status_id: status.id)

    page = nil
    expect(statement_dispatches do
      page = Filters::SettingsStatusPage.load(account.id, category.id, page: '2', limit: 1)
    end).to eq(1)
    expect(page).to have_attributes(filter_id: category.id, title: category.title)
    expect(page.rules).to have_attributes(total_count: 2, current_page: 2)
    expect(page.rules.sole.status.id).to eq(second.status_id)
    expect(Filters::SettingsStatusPage.load(account.id, category.id, page: '3', limit: 1).rules).to be_empty
    foreign_account = Fabricate(:account)
    expect { Filters::SettingsStatusPage.load(foreign_account.id, category.id, page: '1', limit: 1) }
      .to raise_error(ActiveRecord::RecordNotFound)

    repository.destroy_status_rules!(category.id, [first.id, outside.id, 2**80])
    expect(repository.status_rules(category.id).map(&:id)).to eq([second.id])
    expect(repository.status_rule(outside.id).id).to eq(outside.id)
    expect(Status.find(first.status_id).id).to eq(first.status_id)
  end

  it 'publishes once per destroyed rule in the settings batch' do
    first = repository.create_status_rule!(category.id, status_id: status.id)
    second = repository.create_status_rule!(category.id, status_id: Fabricate(:status).id)
    allow(redis).to receive(:publish).and_call_original

    repository.destroy_status_rules!(category.id, [first.id, second.id])

    expect(redis).to have_received(:publish).with("timeline:#{account.id}", { event: :filters_changed }.to_json).twice
    expect(redis).to have_received(:publish).with("timeline:system:#{account.id}", { event: :filters_changed }.to_json).twice
  end

  it 'lets PostgreSQL cascade a deleted status or category without deleting the other side', :aggregate_failures do
    rule = repository.create_status_rule!(category.id, status_id: status.id)
    keyword = repository.create_keyword!(category.id, keyword: 'needle')
    surviving_status = Fabricate(:status)
    surviving_rule = repository.create_status_rule!(category.id, status_id: surviving_status.id)

    status.delete
    expect { repository.status_rule(rule.id) }.to raise_error(ActiveRecord::RecordNotFound)
    expect(repository.find(category.id).keywords.map(&:id)).to eq([keyword.id])

    repository.destroy!(category.id)
    expect { repository.keyword(keyword.id) }.to raise_error(ActiveRecord::RecordNotFound)
    expect { repository.status_rule(surviving_rule.id) }.to raise_error(ActiveRecord::RecordNotFound)
    expect(Status.find(surviving_status.id)).to eq(surviving_status)
  end

  it 'silently purges the account’s filter rows and keeps other accounts unchanged', :aggregate_failures do
    keyword = repository.create_keyword!(category.id, keyword: 'needle')
    rule = repository.create_status_rule!(category.id, status_id: status.id)
    other_account = Fabricate(:account)
    other = Fabricate(:custom_filter, account: other_account)
    allow(redis).to receive(:publish).and_call_original

    repository.purge!

    expect(repository.count).to eq(0)
    expect { repository.keyword(keyword.id) }.to raise_error(ActiveRecord::RecordNotFound)
    expect { repository.status_rule(rule.id) }.to raise_error(ActiveRecord::RecordNotFound)
    expect(described_class.new(other_account).find(other.id)).to have_attributes(id: other.id)
    expect(redis).to_not have_received(:publish)
  end
end
