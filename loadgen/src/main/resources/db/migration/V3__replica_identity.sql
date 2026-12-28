-- Grava a linha anterior completa no WAL para o Debezium preencher o "before" em UPDATE/DELETE.
ALTER TABLE customers REPLICA IDENTITY FULL;
ALTER TABLE vehicles  REPLICA IDENTITY FULL;
ALTER TABLE trips     REPLICA IDENTITY FULL;
ALTER TABLE invoices  REPLICA IDENTITY FULL;
