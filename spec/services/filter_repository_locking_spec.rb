# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FilterRepository, use_transactional_tests: false do
  let(:account) { Fabricate(:account) }
  let(:repository) { described_class.new(account) }
  let(:category) { Fabricate(:custom_filter, account:, title: 'category') }

  around do |example|
    DatabaseCleaner.cleaning { example.run }
  ensure
    Rails.application.load_seed
    Setting.registrations_mode = 'open'
  end

  it 'sees a second keyword committed while the v1 update is waiting for the category lock', :aggregate_failures do
    keyword = repository.create_keyword!(category.id, keyword: 'original')
    with_blocking_write(-> { repository.create_keyword!(category.id, keyword: 'concurrent') }) do
      expect { repository.update_legacy!(keyword.id, { title: 'edited' }, { keyword: 'edited' }) }
        .to raise_error(Mastodon::ValidationError)
    end

    expect(repository.find(category.id).title).to eq('category')
    expect(repository.keywords(category.id).map(&:keyword)).to eq(%w(original concurrent))
  end

  it 'rechecks a keyword deleted while its updater waits for the category lock' do
    keyword = repository.create_keyword!(category.id, keyword: 'original')
    with_blocking_write(-> { repository.destroy_keyword!(keyword.id) }) do
      expect { repository.update_keyword!(keyword.id, keyword: 'edited') }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  it 'replans a keyword patch against the locked row when another column changed', :aggregate_failures do
    keyword = repository.create_keyword!(category.id, keyword: 'original')
    with_blocking_write(-> { repository.update_keyword!(keyword.id, keyword: 'concurrent') }) do
      updated = repository.update_keyword!(keyword.id, whole_word: false)
      expect(updated).to have_attributes(keyword: 'concurrent', whole_word: false)
    end

    expect(repository.keyword(keyword.id)).to have_attributes(keyword: 'concurrent', whole_word: false)
  end

  it 'rechecks a legacy metadata no-op when the parent changes before the keyword write', :aggregate_failures do
    keyword = repository.create_keyword!(category.id, keyword: 'original')
    repository.create_keyword!(category.id, keyword: 'second')
    with_blocking_write(-> { repository.update!(category.id, title: 'concurrent') }) do
      expect { repository.update_legacy!(keyword.id, { title: 'category' }, { whole_word: false }) }
        .to raise_error(Mastodon::ValidationError)
    end

    expect(repository.find(category.id).title).to eq('concurrent')
    expect(repository.keyword(keyword.id).whole_word).to be true
  end

  it 'loads the v2 response rules after a waiting category lock' do
    keyword = repository.create_keyword!(category.id, keyword: 'original')
    with_blocking_write(-> { repository.destroy_keyword!(keyword.id) }) do
      updated = repository.update!(category.id, title: 'edited')
      expect(updated).to have_attributes(title: 'edited', keywords: [])
    end
  end

  it 'does not delete a rule or publish twice when another delete wins the parent lock', :aggregate_failures do
    rule = repository.create_status_rule!(category.id, status_id: Fabricate(:status).id)
    allow(FilterCache).to receive(:invalidate!).and_call_original
    with_blocking_write(-> { repository.destroy_status_rule!(rule.id) }) do
      expect { repository.destroy_status_rule!(rule.id) }.to raise_error(ActiveRecord::RecordNotFound)
    end

    expect(repository.status_rules(category.id)).to be_empty
    expect(FilterCache).to have_received(:invalidate!).with(account.id).once
  end

  it 'rejects a duplicate rule after the competing transaction commits', :aggregate_failures do
    status = Fabricate(:status)
    id = category.id
    with_blocking_write(-> { repository.create_status_rule!(id, status_id: status.id) }) do
      expect { repository.create_status_rule!(id, status_id: status.id) }
        .to raise_error(ActiveRecord::RecordInvalid, 'Validation failed: Status has already been taken')
    end

    expect(repository.status_rules(id).map(&:status_id)).to eq([status.id])
  end

  it 'cascades a rule committed while category deletion was waiting', :aggregate_failures do
    status = Fabricate(:status)
    id = category.id
    rule = with_blocking_write(-> { repository.create_status_rule!(id, status_id: status.id) }) { repository.destroy!(id) }

    expect { repository.status_rule(rule.id) }.to raise_error(ActiveRecord::RecordNotFound)
    expect(Status.exists?(status.id)).to be true
  end

  def with_blocking_write(write)
    reader_pid = ApplicationRecord.lease_connection.raw_connection.backend_pid
    ready = Queue.new
    writer = Thread.new do
      ApplicationRecord.connection_pool.with_connection do |connection|
        connection.transaction do
          result = write.call
          ready << true
          writer_pid = connection.raw_connection.backend_pid
          Timeout.timeout(5) do
            sleep 0.01 until connection.select_value("SELECT #{writer_pid} = ANY(pg_blocking_pids(#{reader_pid}))")
          end
          result
        end
      end
    ensure
      RedisConnection.pool.checkin if Thread.current[:redis]
      Thread.current[:redis] = nil
    end

    Timeout.timeout(5) { ready.pop }
    yield
    writer.value
  ensure
    writer&.kill&.join
  end
end
