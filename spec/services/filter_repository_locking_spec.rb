# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FilterRepository, use_transactional_tests: false, clean_committed_records: true do
  include_context 'with the standalone writer'

  let(:account) { Fabricate(:account) }
  let(:repository) { described_class.new(account) }
  let(:category) { Fabricate(:custom_filter, account:, title: 'category') }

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
    expect(Status.find(status.id)).to eq(status)
  end

  it 'uses one owned delete after locking and defers invalidation until commit', :aggregate_failures do
    filter = category
    keyword = repository.create_keyword!(filter.id, keyword: 'kept')
    rule = repository.create_status_rule!(filter.id, status_id: Fabricate(:status).id)
    allow(FilterCache).to receive(:invalidate!).and_call_original

    events = capture_notifications('sql.qsql') do
      ApplicationRecord.transaction do
        repository.destroy!(filter.id)
        expect { repository.find(filter.id) }.to raise_error(ActiveRecord::RecordNotFound)
        raise ActiveRecord::Rollback
      end
    end

    labels = events.map { |event| event.payload[:label] }.grep(/\AFilterQueries::/)
    expect(labels).to eq(%w(FilterQueries::Category[lock] FilterQueries::DeleteCategory FilterQueries::Category))
    expect(repository.keyword(keyword.id).keyword).to eq('kept')
    expect(repository.status_rule(rule.id).id).to eq(rule.id)
    expect(FilterCache).not_to have_received(:invalidate!)

    repository.destroy!(filter.id)
    expect(FilterCache).to have_received(:invalidate!).with(account.id).once
  end

  it 'exercises exactly the deployed write and lock shapes on a standalone lease' do
    owner = account
    other = Fabricate(:custom_filter)
    status = Fabricate(:status)
    writes = capture_notifications('sql.qsql') do
      with_standalone_writer do
        filter = repository.create!(Filters::Category.new(title: 'category', context: ['home']))
        keyword = repository.create_keyword!(filter.id, keyword: 'first')
        repository.update_keyword!(keyword.id, keyword: 'single')
        repository.update_legacy!(keyword.id, {}, { whole_word: false })
        repository.update_legacy!(keyword.id, { title: 'renamed' }, { keyword: 'renamed' })
        expect { repository.update_keyword!(keyword.id, keyword: '') }.to raise_error(Mastodon::Persistence::RecordInvalid)
        expect(repository.keyword(keyword.id).keyword).to eq('renamed')
        repository.update!(filter.id, title: 'new title', keywords_attributes: [{ id: keyword.id, keyword: 'updated nested' }])
        repository.update!(filter.id, keywords_attributes: [{ id: keyword.id, _destroy: '1' }])
        repository.destroy_keyword!(repository.create_keyword!(filter.id, keyword: 'remove').id)
        repository.destroy_status_rule!(repository.create_status_rule!(filter.id, status_id: status.id).id)
        repository.destroy!(filter.id)
        repository.create!(Filters::Category.new(title: 'purge', context: ['home']))
        repository.purge!
      end
    end

    labels = writes.filter_map { |event| event.payload[:label] }.grep(/\AFilterQueries::(?:Delete|Insert|Lock|Purge|Update|Category\[lock\])/).uniq
    expect(labels).to match_array(Rails.configuration.x.qsql_direct_write_grants.fetch(:filter_write))
    expect(FilterRepository.new(owner).categories).to be_empty
    expect(FilterRepository.new(Account.find(other.account_id)).find(other.id).id).to eq(other.id)
  end

  it 'retains the cached rules and emits no event when a transaction rolls back', :aggregate_failures do
    filter = category
    keyword = repository.create_keyword!(filter.id, keyword: 'kept')
    cache_key = "filters:v3:#{account.id}"
    before = FilterCache.for_account(account.id)
    allow(redis).to receive(:publish).and_call_original

    ApplicationRecord.transaction do
      repository.update_keyword!(keyword.id, keyword: 'rolled back')
      expect(repository.keyword(keyword.id).keyword).to eq('rolled back')
      raise ActiveRecord::Rollback
    end

    expect(Rails.cache.exist?(cache_key)).to be(true)
    expect(FilterCache.for_account(account.id).first.last).to eq(before.first.last)
    expect(repository.keyword(keyword.id).keyword).to eq('kept')
    expect(redis).not_to have_received(:publish)

    repository.update_keyword!(keyword.id, keyword: 'committed')

    expect(Rails.cache.exist?(cache_key)).to be(false)
    expect(FilterCache.for_account(account.id).first.last[:keywords]).to match('committed')
    expect(redis).to have_received(:publish).with("timeline:#{account.id}", '{"event":"filters_changed"}').once
    expect(redis).to have_received(:publish).with("timeline:system:#{account.id}", '{"event":"filters_changed"}').once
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
