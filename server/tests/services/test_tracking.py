"""Owned immutable activity, concurrent rules, and retained deletion history."""

import base64
from datetime import UTC, datetime, timedelta
from io import BytesIO
from uuid import uuid4

import pytest
from PIL import Image
from sqlalchemy import select

from papyrus.core.exceptions import ForbiddenError, ValidationError
from papyrus.models import MediaAsset, SyncBook, SyncGoalPeriod, SyncReadingActivity, SyncReadingGoal, User
from papyrus.schemas.goal import GoalType
from papyrus.schemas.sync import PowerSyncCrudMutation
from papyrus.schemas.tracking import Activity, GoalDefinition, GoalRule, PeriodRecord, StatisticsReset
from papyrus.services import goal_history, goals, media, progress
from papyrus.services.activity_history import activities
from papyrus.services.sync import apply_powersync_upload_batch
from tests.services.test_sync import _create_book, _create_user


def mutation(table, payload):
    return PowerSyncCrudMutation(
        table=table,
        op="PUT",
        id=str(payload.id),
        op_data={"payload": payload.model_dump(mode="json")},
    )


async def setup(session, now: datetime | None = None):
    owner = await _create_user(session, f"{uuid4()}@example.com")
    book = await _create_book(session, owner)

    if now is None:
        now = datetime.now(UTC) - timedelta(minutes=30)

    goal = GoalDefinition(
        id=uuid4(),
        goal_type="reading_time",
        target_value=30,
        time_period="daily",
        start_date=now.replace(
            hour=0,
            minute=0,
            second=0,
            microsecond=0,
        ),
        end_date=(now + timedelta(days=1)).replace(
            hour=0,
            minute=0,
            second=0,
            microsecond=0,
        ),
        created_at=now,
        rules=[GoalRule(at=now, target=30)],
    )

    activity = Activity(
        id=uuid4(),
        book_id=book.book_id,
        book_title=book.title,
        start_time=now,
        end_time=now + timedelta(minutes=10),
        created_at=now + timedelta(minutes=10),
    )

    await session.commit()
    return owner.user_id, book.book_id, goal, activity


@pytest.mark.parametrize("preview", ["absent", "pending", "malformed"])
async def test_removed_book_keeps_metadata_and_thumbnail_until_history_resets(
    test_session_maker, monkeypatch, tmp_path, preview
):
    monkeypatch.setattr(media, "media_root", lambda: tmp_path)
    async with test_session_maker() as session:
        owner, book_id, _, activity = await setup(session)
        await apply_powersync_upload_batch(session, owner, [mutation("reading_activities", activity)])
        book = await session.get(SyncBook, book_id)
        cover = tmp_path / "source.png"
        Image.new("RGB", (500, 800), "blue").save(cover)
        asset = await media.import_media_path(session, owner, book_id=book_id, kind="cover_image", source_path=cover)
        original = media.asset_path(asset)
        book.custom_metadata = {"genre": "Essays", "reader_locator": {"position": 3}}
        book.author = "Updated author"
        book.co_authors = ["Coauthor"]
        unread = await _create_book(session, await session.get(User, owner))
        unread_id = unread.book_id
        await session.commit()

        batch = [PowerSyncCrudMutation(table="books", op="DELETE", id=str(key)) for key in [book_id, unread_id]]
        if preview != "absent":
            image_data = BytesIO()
            Image.new("RGB", (108, 162), "red").save(image_data, "JPEG")
            value = base64.b64encode(image_data.getvalue()).decode() if preview == "pending" else "invalid!"
            batch[0].op_data = {"cover_image_url": f"data:image/jpeg;base64,{value}"}

        async def fail_commit():
            raise RuntimeError("Simulated commit failure")

        with monkeypatch.context() as rollback:
            rollback.setattr(session, "commit", fail_commit)
            with pytest.raises(RuntimeError, match="Simulated commit failure"):
                await apply_powersync_upload_batch(session, owner, batch)

        assert original.exists()
        assert not list(tmp_path.rglob("*.jpg"))
        await apply_powersync_upload_batch(session, owner, batch)
        await apply_powersync_upload_batch(session, owner, batch)
        session.expire_all()
        saved = await session.get(SyncBook, book_id)
        assert saved.deleted_at is not None
        assert saved.owner_user_id == owner
        assert saved.author == "Updated author"
        assert saved.co_authors == ["Coauthor"]
        assert saved.custom_metadata == {"genre": "Essays"}
        assert await session.get(SyncBook, unread_id) is None
        assert not original.exists()
        thumbnail = media.asset_path(await session.get(MediaAsset, saved.cover_media_id))
        with Image.open(thumbnail) as image:
            assert image.height == 162
            red, _, blue = image.getpixel((0, 0))
            assert (red > blue) == (preview == "pending")

        stale = PowerSyncCrudMutation(table="books", op="PUT", id=str(book_id), op_data={"title": "Revived"})
        assert await apply_powersync_upload_batch(session, owner, [stale]) == 0
        assert saved.title == activity.book_title
        later = activity.end_time + timedelta(seconds=1)
        reversal = Activity(
            id=uuid4(),
            book_id=book_id,
            book_title=activity.book_title,
            start_time=later,
            end_time=later,
            created_at=later,
            kind="reversal",
            correction_of=activity.id,
        )
        await apply_powersync_upload_batch(session, owner, [mutation("reading_activities", reversal)])
        for at in (activity.start_time, activity.end_time):
            reset = StatisticsReset(id=owner, reset_at=at)
            await apply_powersync_upload_batch(session, owner, [mutation("statistics_resets", reset)])
            assert thumbnail.exists() == (at < activity.end_time)
        assert await session.get(SyncBook, book_id) is None
        assert (await session.get(SyncReadingActivity, activity.id)).payload == activity.model_dump(mode="json")


async def test_tracking_retries_are_idempotent_and_mutation_is_atomic(test_session_maker):
    async with test_session_maker() as session:
        owner, book_id, goal, activity = await setup(session)
        batch = [mutation("reading_goals", goal), mutation("reading_activities", activity)]
        await apply_powersync_upload_batch(session, owner, batch)
        await apply_powersync_upload_batch(session, owner, batch)
        assert len((await session.execute(select(SyncReadingActivity))).scalars().all()) == 1
        changed = activity.model_copy(update={"pages": 99})

        with pytest.raises(ValidationError):
            await apply_powersync_upload_batch(
                session,
                owner,
                [
                    PowerSyncCrudMutation(
                        table="books",
                        op="PATCH",
                        id=str(book_id),
                        op_data={"title": "Should roll back"},
                    ),
                    mutation("reading_activities", changed),
                ],
            )

        assert (await session.get(SyncReadingActivity, activity.id)).payload["pages"] == 0
        assert (await session.get(SyncBook, book_id)).title == activity.book_title


async def test_tracking_ownership_applies_to_payload_references(test_session_maker):
    async with test_session_maker() as session:
        owner, book_id, goal, activity = await setup(session)
        intruder = await _create_user(session, f"{uuid4()}@example.com")
        intruder_id = intruder.user_id
        await session.commit()

        with pytest.raises(ForbiddenError):
            await apply_powersync_upload_batch(session, intruder_id, [mutation("reading_activities", activity)])

        assert await session.get(SyncReadingActivity, activity.id) is None

        await apply_powersync_upload_batch(
            session,
            owner,
            [mutation("reading_goals", goal), mutation("reading_activities", activity)],
        )

        with pytest.raises(ForbiddenError):
            await apply_powersync_upload_batch(session, intruder_id, [mutation("reading_goals", goal)])


async def test_only_the_owner_can_remove_an_archived_entry_after_goal_deletion(test_session_maker):
    async with test_session_maker() as session:
        owner, _, goal, activity = await setup(session, now=datetime.now(UTC) - timedelta(hours=26))
        other, _, _, _ = await setup(session)
        await apply_powersync_upload_batch(
            session, owner, [mutation("reading_goals", goal), mutation("reading_activities", activity)]
        )
        delete_goal = PowerSyncCrudMutation(table="reading_goals", op="DELETE", id=str(goal.id))
        await apply_powersync_upload_batch(session, owner, [delete_goal])
        periods = (await session.execute(select(SyncGoalPeriod))).scalars().all()
        archived = next(
            PeriodRecord.model_validate(row.payload) for row in periods if row.payload["definition"]["is_archived"]
        )
        earlier = next(row.id for row in periods if not row.payload["definition"]["is_archived"])
        remove = PowerSyncCrudMutation(table="goal_periods", op="DELETE", id=str(archived.id))

        with pytest.raises(ForbiddenError):
            await apply_powersync_upload_batch(session, other, [remove])

        with pytest.raises(ValidationError, match="Only archived"):
            await apply_powersync_upload_batch(session, owner, [remove.model_copy(update={"id": str(earlier)})])

        assert await apply_powersync_upload_batch(session, owner, [remove]) == 1
        assert await apply_powersync_upload_batch(session, owner, [remove, mutation("goal_periods", archived)]) == 0
        assert await session.get(SyncGoalPeriod, archived.id) is None
        assert await session.get(SyncGoalPeriod, earlier) is not None
        assert await session.get(SyncReadingActivity, activity.id) is not None


async def test_deleting_an_archived_goal_does_not_recreate_it(test_session_maker):
    async with test_session_maker() as session:
        created = (datetime.now(UTC) - timedelta(days=1)).replace(hour=12, minute=0)
        owner, _, goal, _ = await setup(session, now=created)
        goal.is_active = False
        goal.is_archived = True
        goal.rules.append(GoalRule(at=goal.created_at + timedelta(minutes=1), target=30, active=False, archived=True))
        await apply_powersync_upload_batch(session, owner, [mutation("reading_goals", goal)])
        await goals.delete_goal(session, owner, goal.id)
        assert await session.get(SyncReadingGoal, goal.id) is None
        assert (await session.execute(select(SyncGoalPeriod))).scalars().all() == []


@pytest.mark.parametrize("operation", ["PUT", "PATCH"])
async def test_period_snapshot_retries_are_allowed_but_rule_changes_are_rejected(test_session_maker, operation):
    async with test_session_maker() as session:
        owner, _, goal, _ = await setup(session)

        period = PeriodRecord(
            id=uuid4(),
            goal_id=goal.id,
            definition=goal.model_copy(update={"is_recurring": False}),
        )

        await apply_powersync_upload_batch(
            session,
            owner,
            [mutation("reading_goals", goal), mutation("goal_periods", period)],
        )

        retry = mutation("goal_periods", period).model_copy(update={"op": operation})
        await apply_powersync_upload_batch(session, owner, [retry])

        changed = period.model_copy(
            update={
                "definition": period.definition.model_copy(
                    update={"target_value": 50, "rules": [GoalRule(at=goal.created_at, target=50)]}
                )
            }
        )

        rewrite = mutation("goal_periods", changed).model_copy(update={"op": operation})

        with pytest.raises(ValidationError, match="immutable"):
            await apply_powersync_upload_batch(session, owner, [rewrite])

        persisted = await session.get(SyncGoalPeriod, period.id)
        assert PeriodRecord.model_validate(persisted.payload) == period


async def test_goal_rule_branches_merge_without_rewriting_existing_history(test_session_maker):
    async with test_session_maker() as session:
        owner, _, goal, _ = await setup(session)
        await apply_powersync_upload_batch(session, owner, [mutation("reading_goals", goal)])

        first = goal.model_copy(
            update={
                "target_value": 20,
                "rules": [*goal.rules, GoalRule(at=goal.created_at + timedelta(minutes=5), target=20)],
            }
        )

        second = goal.model_copy(
            update={
                "target_value": 40,
                "rules": [*goal.rules, GoalRule(at=goal.created_at + timedelta(minutes=10), target=40)],
            }
        )

        await apply_powersync_upload_batch(session, owner, [mutation("reading_goals", first)])
        await apply_powersync_upload_batch(session, owner, [mutation("reading_goals", second)])
        row = await session.get(SyncReadingGoal, goal.id)
        result = GoalDefinition.model_validate(row.payload)
        assert [rule.target for rule in result.rules] == [30, 20, 40]
        assert result.target_value == 40
        rewrite = goal.model_copy(update={"target_value": 10, "rules": [GoalRule(at=goal.created_at, target=10)]})

        with pytest.raises(ValidationError):
            await apply_powersync_upload_batch(session, owner, [mutation("reading_goals", rewrite)])


@pytest.mark.parametrize(
    "minutes_from_midnight,expected_period_count,first_period_archived",
    [(-1, 1, True), (0, 1, False), (1, 2, False)],
)
async def test_book_goal_deletion_preserves_activity_and_periods(
    test_session_maker,
    monkeypatch,
    minutes_from_midnight,
    expected_period_count,
    first_period_archived,
):
    async with test_session_maker() as session:
        owner, book_id, goal, activity = await setup(session, now=datetime(2026, 1, 1, 12, tzinfo=UTC))
        deletion_at = goal.end_date + timedelta(minutes=minutes_from_midnight)

        class DeletionTime(datetime):
            @classmethod
            def now(cls, tz=None):
                return deletion_at.astimezone(tz)

        monkeypatch.setattr(goal_history, "datetime", DeletionTime)

        await apply_powersync_upload_batch(
            session,
            owner,
            [mutation("reading_goals", goal), mutation("reading_activities", activity)],
        )

        await apply_powersync_upload_batch(
            session,
            owner,
            [
                PowerSyncCrudMutation(
                    table="books",
                    op="DELETE",
                    id=str(book_id),
                ),
                PowerSyncCrudMutation(
                    table="reading_goals",
                    op="DELETE",
                    id=str(goal.id),
                ),
            ],
        )

        assert await session.get(SyncReadingActivity, activity.id) is not None
        periods = (await session.execute(select(SyncGoalPeriod))).scalars().all()
        definitions = sorted(
            [GoalDefinition.model_validate(period.payload["definition"]) for period in periods],
            key=lambda definition: definition.start_date,
        )

        assert len(definitions) == expected_period_count
        assert definitions[0].start_date == goal.start_date
        assert definitions[0].end_date == min(goal.end_date, deletion_at)
        assert definitions[0].is_archived == first_period_archived

        if expected_period_count == 2:
            assert definitions[1].start_date == goal.end_date
            assert definitions[1].end_date == deletion_at
            assert definitions[1].is_archived

        assert await session.get(SyncReadingGoal, goal.id) is None
        await apply_powersync_upload_batch(session, owner, [mutation("reading_goals", goal)])
        assert await session.get(SyncReadingGoal, goal.id) is None
        at = datetime.now(UTC)

        reverse = Activity(
            id=uuid4(),
            book_id=book_id,
            book_title=activity.book_title,
            start_time=at,
            end_time=at,
            created_at=at,
            kind="reversal",
            correction_of=activity.id,
        )

        await apply_powersync_upload_batch(session, owner, [mutation("reading_activities", reverse)])
        assert await session.get(SyncReadingActivity, reverse.id) is not None


async def test_selected_book_goals_validate_every_owner_and_keep_selection_immutable(test_session_maker):
    async with test_session_maker() as session:
        owner, book_id, goal, _ = await setup(session)
        from papyrus.models import User

        user = await session.get(User, owner)
        other = await _create_book(session, user)
        foreign_owner = await _create_user(session, f"{uuid4()}@example.com")
        foreign = await _create_book(session, foreign_owner)
        other_id, foreign_id = other.book_id, foreign.book_id
        await session.commit()
        selected = goal.model_copy(update={"scope": "book", "scope_id": book_id, "book_ids": [book_id, other_id]})
        await apply_powersync_upload_batch(session, owner, [mutation("reading_goals", selected)])
        await apply_powersync_upload_batch(session, owner, [mutation("reading_goals", selected)])
        persisted = GoalDefinition.model_validate((await session.get(SyncReadingGoal, goal.id)).payload)
        assert set(persisted.selected_book_ids) == {book_id, other_id}
        changed = selected.model_copy(update={"book_ids": [book_id]})

        with pytest.raises(ValidationError, match="replacement"):
            await apply_powersync_upload_batch(session, owner, [mutation("reading_goals", changed)])

        history = PeriodRecord(
            id=uuid4(),
            goal_id=selected.id,
            definition=selected.model_copy(update={"is_recurring": False}),
        )

        await apply_powersync_upload_batch(session, owner, [mutation("goal_periods", history)])

        assert set(
            GoalDefinition.model_validate(
                (await session.get(SyncGoalPeriod, history.id)).payload["definition"]
            ).book_ids
        ) == {book_id, other_id}

        foreign_history = history.model_copy(
            update={
                "id": uuid4(),
                "definition": history.definition.model_copy(update={"book_ids": [book_id, foreign_id]}),
            }
        )

        with pytest.raises(ForbiddenError):
            await apply_powersync_upload_batch(session, owner, [mutation("goal_periods", foreign_history)])

        invalid = selected.model_copy(update={"id": uuid4(), "book_ids": [book_id, foreign_id]})

        with pytest.raises(ForbiddenError):
            await apply_powersync_upload_batch(session, owner, [mutation("reading_goals", invalid)])

        assert await session.get(SyncReadingGoal, invalid.id) is None

        assert set(GoalDefinition.model_validate((await session.get(SyncReadingGoal, goal.id)).payload).book_ids) == {
            book_id,
            other_id,
        }


async def test_completion_target_is_bounded_by_distinct_selected_books(test_session_maker):
    async with test_session_maker() as session:
        owner, book_id, goal, _ = await setup(session)

        invalid = goal.model_copy(
            update={
                "scope": "book",
                "scope_id": book_id,
                "book_ids": [book_id, book_id],
                "goal_type": GoalType.BOOKS_COUNT,
                "target_value": 2,
                "rules": [GoalRule(at=goal.created_at, target=2)],
            }
        )

        with pytest.raises(ValidationError, match="number of selected books"):
            await apply_powersync_upload_batch(session, owner, [mutation("reading_goals", invalid)])

        single = invalid.model_copy(update={"book_ids": []})

        with pytest.raises(ValidationError, match="number of selected books"):
            await apply_powersync_upload_batch(session, owner, [mutation("reading_goals", single)])

        assert await session.get(SyncReadingGoal, goal.id) is None


async def test_offline_resets_advance_only_the_owner_and_clip_late_sessions(test_session_maker, monkeypatch):
    """Keep the reset and its remaining four minutes within the same recurring goal day."""
    evaluation_time = datetime(2026, 1, 1, 12, tzinfo=UTC)

    class GoalTime(datetime):
        @classmethod
        def now(cls, tz=None):
            return evaluation_time.astimezone(tz)

    monkeypatch.setattr(goals, "datetime", GoalTime)

    async with test_session_maker() as session:
        owner, _, goal, activity = await setup(session, now=evaluation_time - timedelta(minutes=30))
        cutoff = activity.start_time + timedelta(minutes=6)
        latest = StatisticsReset(id=owner, reset_at=cutoff)
        earlier = StatisticsReset(id=owner, reset_at=activity.start_time)
        # A queued insert staged against an older server can replay as a PATCH.
        first_reset = mutation("statistics_resets", latest).model_copy(update={"op": "PATCH"})
        await apply_powersync_upload_batch(session, owner, [first_reset])
        stale = activity.model_copy(update={"id": uuid4(), "end_time": cutoff})
        await apply_powersync_upload_batch(
            session,
            owner,
            [
                mutation("statistics_resets", earlier),
                mutation("reading_goals", goal),
                mutation("reading_activities", stale),
                mutation("reading_activities", activity),
            ],
        )
        ledger = await activities(session, owner, (activity.start_time, activity.end_time))
        assert [entry.id for entry in ledger] == [activity.id]
        assert ledger[0].start_time == cutoff
        assert (await goals.get_goal(session, owner, goal.id)).current_value == 4
        stats = await progress.statistics(session, owner, activity.start_time.date(), activity.end_time.date())
        assert stats.totals.reading_time_minutes == 4
        attacker = await _create_user(session, f"{uuid4()}@example.com")
        attacker_id = attacker.user_id
        await session.commit()

        with pytest.raises(ForbiddenError):
            await apply_powersync_upload_batch(session, attacker_id, [mutation("statistics_resets", latest)])

        assert await activities(session, attacker_id, (activity.start_time, activity.end_time)) == []


async def test_delayed_activity_keeps_its_own_deleted_book_reference(test_session_maker):
    async with test_session_maker() as session:
        owner, book_id, _, activity = await setup(session)
        deletion = PowerSyncCrudMutation(table="books", op="DELETE", id=str(book_id))
        assert await apply_powersync_upload_batch(session, owner, [deletion]) == 1
        other = await _create_user(session, "other@example.com")
        replacement = PowerSyncCrudMutation(table="books", op="PUT", id=str(book_id), data={"title": "Other"})
        assert await apply_powersync_upload_batch(session, other.user_id, [replacement]) == 1
        delayed = mutation("reading_activities", activity)
        assert await apply_powersync_upload_batch(session, owner, [delayed]) == 1
        assert (await session.get(SyncReadingActivity, activity.id)).owner_user_id == owner
        assert (await session.get(SyncBook, book_id)).owner_user_id == other.user_id


async def test_history_pages_resolve_late_corrections_and_repeated_page_credits(test_session_maker):
    async with test_session_maker() as session:
        start = datetime(2026, 1, 1, 10, tzinfo=UTC)
        owner, book, _, activity = await setup(session, start)
        compact = Activity.model_validate(
            {
                **activity.model_dump(),
                "source": "reader",
                "end_time": start + timedelta(seconds=30),
                "coverage": [
                    {"key": "page", "start": 0, "end": 1, "pages_per_unit": 1, "credit_offsets_us": [20000000, 0]}
                ],
            }
        )
        other = activity.model_copy(update={"id": uuid4()})
        undo_time = start + timedelta(days=1)
        undo = activity.model_copy(
            update={
                "id": uuid4(),
                "kind": "reversal",
                "correction_of": activity.id,
                "start_time": undo_time,
                "end_time": undo_time,
                "created_at": undo_time,
            }
        )
        await apply_powersync_upload_batch(
            session, owner, [mutation("reading_activities", item) for item in (compact, other)]
        )
        end = start + timedelta(seconds=15)
        ledger = await activities(session, owner, (start, end))
        assert progress.project_goal(progress.totals_definition(start, end), ledger, end)["pages"] == 1

        async def page(number):
            return await progress.list_sessions(
                session, owner, progress.SessionQuery(number, 1, book, start.date(), start.date())
            )

        assert [(await page(i)).sessions[0].session_id for i in [1, 2]] == sorted([compact.id, other.id])
        assert (await page(3)).pagination.total == 2
        await apply_powersync_upload_batch(session, owner, [mutation("reading_activities", undo)])
        assert (await page(1)).pagination.total == 1
        assert [row.id for row in await activities(session, owner, (start, end))] == [other.id]
