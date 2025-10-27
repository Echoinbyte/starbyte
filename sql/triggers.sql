CREATE TRIGGER trg_byte_expiration CREATE TRIGGER trg_byte_expiration BEFORE INSERT OR UPDATE ON public.bytes FOR EACH ROW EXECUTE FUNCTION handle_byte_expiration();

CREATE TRIGGER trg_byte_first_instance CREATE TRIGGER trg_byte_first_instance AFTER INSERT ON public.bytes FOR EACH ROW EXECUTE FUNCTION create_first_byte_instance();

CREATE TRIGGER trg_byte_instance_autospawn CREATE TRIGGER trg_byte_instance_autospawn AFTER UPDATE ON public.byte_instances FOR EACH ROW EXECUTE FUNCTION create_next_byte_instance();

CREATE TRIGGER trg_byte_instance_reward CREATE TRIGGER trg_byte_instance_reward AFTER UPDATE ON public.byte_instances FOR EACH ROW EXECUTE FUNCTION distribute_stardust_on_instance_close();

CREATE TRIGGER trg_stars_display_name CREATE TRIGGER trg_stars_display_name BEFORE INSERT OR UPDATE ON public.stars FOR EACH ROW EXECUTE FUNCTION set_display_name_default();