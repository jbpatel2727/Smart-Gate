-- photo_path was "not null" since 0005 (every visit was required to have a
-- photo at creation) -- but the retention job needs to clear it once the
-- file is deleted, which that constraint flatly rejects. Confirmed in
-- smartgate-qa-test: cleanup-visitor-photos successfully deleted the Storage
-- object, then its own UPDATE ... SET photo_path = null failed with
-- "null value in column \"photo_path\" violates not-null constraint".
-- A visit whose photo has aged out is exactly the state this column must now
-- be able to represent, so it becomes nullable; nothing in the insert path
-- changes -- every new visit still supplies a real photo_path at creation.
alter table public.visits alter column photo_path drop not null;
