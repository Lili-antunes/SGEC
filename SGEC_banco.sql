-- SGEC - Sistema de Gestão de Espaços Compartilhados
-- Banco ajustado ao Projeto Interdisciplinar (PostgreSQL).
-- Script para um BANCO NOVO. Execute uma única vez.
-- Versão didática: tabelas, relacionamentos, restrições e dados de exemplo.
-- Não contém as rotinas avançadas de auditoria/QR Code/estoque do SQL original.

CREATE EXTENSION IF NOT EXISTS btree_gist;
CREATE SCHEMA IF NOT EXISTS sgec;
SET search_path TO sgec, public;

-- 1. EMPRESAS
CREATE TABLE empresas (
    id              SERIAL PRIMARY KEY,
    razao_social     VARCHAR(150) NOT NULL,
    nome_fantasia   VARCHAR(100),
    cnpj            VARCHAR(14) UNIQUE,
    telefone        VARCHAR(20),
    email           VARCHAR(150),
    responsavel     VARCHAR(120),
    criado_em       TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    ativo           BOOLEAN NOT NULL DEFAULT TRUE,
    CHECK (cnpj IS NULL OR cnpj ~ '^[0-9]{14}$')
);

-- 2. USUÁRIOS
CREATE TABLE usuarios (
    id              SERIAL PRIMARY KEY,
    nome            VARCHAR(120) NOT NULL,
    email           VARCHAR(150) NOT NULL UNIQUE,
    senha_hash      TEXT NOT NULL,
    documento       VARCHAR(14) UNIQUE,
    telefone        VARCHAR(20),
    perfil          VARCHAR(20) NOT NULL
                    CHECK (perfil IN ('ADMIN','GESTOR','SOLICITANTE','RECEPCAO')),
    empresa_id      INTEGER REFERENCES empresas(id),
    criado_em       TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    ativo           BOOLEAN NOT NULL DEFAULT TRUE
);

-- 3. ESPAÇOS
CREATE TABLE espacos (
    id              SERIAL PRIMARY KEY,
    nome            VARCHAR(120) NOT NULL UNIQUE,
    tipo            VARCHAR(30) NOT NULL
                    CHECK (tipo IN ('COWORKING','LABORATORIO','SALA_REUNIAO','AUDITORIO','ESTACAO')),
    capacidade      INTEGER NOT NULL CHECK (capacidade > 0),
    descricao       TEXT,
    localizacao     VARCHAR(120),
    buffer_minutos  INTEGER NOT NULL DEFAULT 15 CHECK (buffer_minutos >= 0),
    ativo           BOOLEAN NOT NULL DEFAULT TRUE
);

-- 4. DISPONIBILIDADE SEMANAL
-- dia_semana: 0=domingo, 1=segunda, ... 6=sábado
CREATE TABLE disponibilidade (
    id              SERIAL PRIMARY KEY,
    espaco_id       INTEGER NOT NULL REFERENCES espacos(id) ON DELETE CASCADE,
    dia_semana      SMALLINT NOT NULL CHECK (dia_semana BETWEEN 0 AND 6),
    hora_inicio     TIME NOT NULL,
    hora_fim        TIME NOT NULL,
    uso_externo     BOOLEAN NOT NULL DEFAULT TRUE,
    CHECK (hora_inicio < hora_fim),
    UNIQUE (espaco_id, dia_semana, hora_inicio, hora_fim)
);

-- 5. RESERVAS
CREATE TABLE reservas (
    id                  SERIAL PRIMARY KEY,
    espaco_id           INTEGER NOT NULL REFERENCES espacos(id),
    solicitante_id      INTEGER NOT NULL REFERENCES usuarios(id),
    empresa_id          INTEGER REFERENCES empresas(id),
    inicio              TIMESTAMP NOT NULL,
    fim                 TIMESTAMP NOT NULL,
    quantidade_pessoas  INTEGER NOT NULL DEFAULT 1 CHECK (quantidade_pessoas > 0),
    finalidade          VARCHAR(200) NOT NULL,
    observacoes         TEXT,
    status              VARCHAR(20) NOT NULL DEFAULT 'PENDENTE'
                        CHECK (status IN ('PENDENTE','APROVADA','RECUSADA','CANCELADA')),
    justificativa       TEXT,
    decidido_por        INTEGER REFERENCES usuarios(id),
    decidido_em         TIMESTAMP,
    criado_em           TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK (inicio < fim)
);

-- Impede duas reservas APROVADAS de ocuparem o mesmo espaço ao mesmo tempo.
-- Reservas pendentes podem coexistir; a gestão decide qual aprovar.
ALTER TABLE reservas
ADD CONSTRAINT reserva_sem_conflito
EXCLUDE USING gist (
    espaco_id WITH =,
    tsrange(inicio, fim, '[)') WITH &&
)
WHERE (status = 'APROVADA');

-- 6. HISTÓRICO DE STATUS
CREATE TABLE historico_reservas (
    id              SERIAL PRIMARY KEY,
    reserva_id      INTEGER NOT NULL REFERENCES reservas(id) ON DELETE CASCADE,
    status_anterior VARCHAR(20),
    status_novo    VARCHAR(20) NOT NULL,
    usuario_id      INTEGER REFERENCES usuarios(id),
    justificativa   TEXT,
    ocorrido_em     TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 7. RECURSOS (equipamentos ou insumos)
CREATE TABLE recursos (
    id              SERIAL PRIMARY KEY,
    nome            VARCHAR(120) NOT NULL UNIQUE,
    tipo            VARCHAR(20) NOT NULL CHECK (tipo IN ('EQUIPAMENTO','INSUMO')),
    descricao       TEXT,
    unidade         VARCHAR(20) NOT NULL DEFAULT 'UN',
    ativo           BOOLEAN NOT NULL DEFAULT TRUE
);

-- 8. RECURSOS DISPONÍVEIS EM CADA ESPAÇO
CREATE TABLE espaco_recursos (
    id              SERIAL PRIMARY KEY,
    espaco_id       INTEGER NOT NULL REFERENCES espacos(id) ON DELETE CASCADE,
    recurso_id      INTEGER NOT NULL REFERENCES recursos(id),
    quantidade      NUMERIC(10,2) NOT NULL DEFAULT 1 CHECK (quantidade >= 0),
    UNIQUE (espaco_id, recurso_id)
);

-- 9. RECURSOS SOLICITADOS PARA UMA RESERVA
CREATE TABLE reserva_recursos (
    id              SERIAL PRIMARY KEY,
    reserva_id      INTEGER NOT NULL REFERENCES reservas(id) ON DELETE CASCADE,
    recurso_id      INTEGER NOT NULL REFERENCES recursos(id),
    quantidade      NUMERIC(10,2) NOT NULL CHECK (quantidade > 0),
    observacao      TEXT,
    UNIQUE (reserva_id, recurso_id)
);

-- 10. INTEGRANTES DE UMA RESERVA
CREATE TABLE integrantes_reserva (
    id              SERIAL PRIMARY KEY,
    reserva_id      INTEGER NOT NULL REFERENCES reservas(id) ON DELETE CASCADE,
    nome            VARCHAR(120) NOT NULL,
    documento       VARCHAR(14),
    email           VARCHAR(150)
);

-- 11. BLOQUEIOS (manutenção ou evento interno)
CREATE TABLE bloqueios (
    id              SERIAL PRIMARY KEY,
    espaco_id       INTEGER NOT NULL REFERENCES espacos(id),
    inicio          TIMESTAMP NOT NULL,
    fim             TIMESTAMP NOT NULL,
    motivo           VARCHAR(200) NOT NULL,
    criado_por      INTEGER REFERENCES usuarios(id),
    ativo           BOOLEAN NOT NULL DEFAULT TRUE,
    CHECK (inicio < fim)
);

-- Índices para consultas comuns (agenda, solicitações e histórico).
CREATE INDEX idx_reservas_espaco_data ON reservas(espaco_id, inicio, fim);
CREATE INDEX idx_reservas_solicitante ON reservas(solicitante_id, criado_em DESC);
CREATE INDEX idx_reservas_status ON reservas(status);
CREATE INDEX idx_historico_reserva ON historico_reservas(reserva_id, ocorrido_em);
CREATE INDEX idx_disponibilidade_espaco ON disponibilidade(espaco_id, dia_semana);

-- VIEW: catálogo de espaços com seus equipamentos.
CREATE VIEW vw_catalogo_espacos AS
SELECT
    e.id,
    e.nome,
    e.tipo,
    e.capacidade,
    e.descricao,
    e.localizacao,
    e.ativo,
    COALESCE(
        STRING_AGG(r.nome || ' (' || er.quantidade || ')', ', ' ORDER BY r.nome),
        'Nenhum recurso cadastrado'
    ) AS recursos
FROM espacos e
LEFT JOIN espaco_recursos er ON er.espaco_id = e.id
LEFT JOIN recursos r ON r.id = er.recurso_id
GROUP BY e.id;

-- VIEW: reservas com nome do espaço e do solicitante.
CREATE VIEW vw_reservas AS
SELECT
    r.id,
    e.nome AS espaco,
    u.nome AS solicitante,
    r.inicio,
    r.fim,
    r.quantidade_pessoas,
    r.finalidade,
    r.status,
    r.justificativa
FROM reservas r
JOIN espacos e ON e.id = r.espaco_id
JOIN usuarios u ON u.id = r.solicitante_id;

-- ==========================
-- DADOS DE EXEMPLO DO PROTÓTIPO
-- ==========================

INSERT INTO empresas (razao_social, nome_fantasia, cnpj, telefone, email, responsavel)
VALUES
('Inova Espaços Compartilhados Ltda.', 'Inova Coworking', '12345678000190',
 '(11) 98765-4321', 'contato@inovacoworking.com.br', 'Mariana Oliveira Souza');

INSERT INTO usuarios (nome, email, senha_hash, documento, telefone, perfil, empresa_id)
VALUES
('Administrador SGEC', 'admin@sgec.com.br', 'HASH_DE_EXEMPLO_NAO_USAR_EM_PRODUCAO', NULL, NULL, 'ADMIN', NULL),
('Maria Costa', 'maria@example.com', 'HASH_DE_EXEMPLO', '12345678901', '(11) 90000-0001', 'SOLICITANTE', 1),
('Rafael Andrade', 'rafael@example.com', 'HASH_DE_EXEMPLO', '12345678902', '(11) 90000-0002', 'GESTOR', NULL),
('Recepção SGEC', 'recepcao@example.com', 'HASH_DE_EXEMPLO', NULL, '(11) 90000-0003', 'RECEPCAO', NULL);

INSERT INTO espacos (nome, tipo, capacidade, descricao, localizacao)
VALUES
('Lab Maker Norte', 'LABORATORIO', 16, 'Laboratório multidisciplinar para projetos e prototipagem.', 'Bloco Norte'),
('Sala Horizonte', 'SALA_REUNIAO', 10, 'Sala de reunião com mesa e quadro digital.', 'Bloco Central'),
('Coworking Ágora', 'COWORKING', 32, 'Área compartilhada de trabalho.', 'Bloco Ágora'),
('Laboratório de Eletrônica 2', 'LABORATORIO', 20, 'Laboratório para montagem de circuitos e testes.', 'Bloco de Laboratórios'),
('Auditório', 'AUDITORIO', 50, 'Espaço para palestras e apresentações.', 'Bloco Principal');

-- Exemplo: espaços disponíveis de segunda a sexta, das 08h às 18h.
INSERT INTO disponibilidade (espaco_id, dia_semana, hora_inicio, hora_fim, uso_externo)
SELECT id, dia, '08:00', '18:00', TRUE
FROM espacos
CROSS JOIN generate_series(1,5) AS dia;

INSERT INTO recursos (nome, tipo, descricao, unidade)
VALUES
('Microscópio', 'EQUIPAMENTO', 'Microscópio para atividades de laboratório.', 'UN'),
('Projetor', 'EQUIPAMENTO', 'Projetor multimídia.', 'UN'),
('Kit de solda', 'EQUIPAMENTO', 'Kit para montagem e soldagem de circuitos.', 'UN'),
('Quadro digital', 'EQUIPAMENTO', 'Quadro digital para apresentações.', 'UN'),
('Osciloscópio', 'EQUIPAMENTO', 'Equipamento para análise de sinais eletrônicos.', 'UN');

-- Vincula os recursos disponíveis em cada espaço.
INSERT INTO espaco_recursos (espaco_id, recurso_id, quantidade)
VALUES
(1, 1, 5), (1, 3, 4), (1, 5, 3),
(2, 2, 1), (2, 4, 1),
(3, 2, 2), (3, 4, 1),
(4, 1, 2), (4, 3, 4), (4, 5, 3);

-- Solicitações de exemplo. Datas relativas ao dia em que o script for executado.
INSERT INTO reservas (espaco_id, solicitante_id, empresa_id, inicio, fim, quantidade_pessoas, finalidade, observacoes, status)
VALUES
(2, 2, 1, (CURRENT_DATE + 3) + TIME '09:00',
         (CURRENT_DATE + 3) + TIME '10:30', 6,
 'Reunião de alinhamento', 'Reunião da equipe de projetos.', 'PENDENTE'),
(4, 2, 1, (CURRENT_DATE + 4) + TIME '09:00',
         (CURRENT_DATE + 4) + TIME '13:00', 3,
 'Aula prática / atividade acadêmica', 'Montagem de circuitos e testes de protótipos.', 'PENDENTE');

INSERT INTO integrantes_reserva (reserva_id, nome, email)
VALUES
(2, 'Ana Martins', 'ana@example.com'),
(2, 'Bruno Pereira', 'bruno@example.com');

INSERT INTO reserva_recursos (reserva_id, recurso_id, quantidade, observacao)
VALUES
(2, 3, 4, 'Kits de solda para a atividade');

-- Exemplos de consultas para conferir os dados:
-- SELECT * FROM vw_catalogo_espacos ORDER BY nome;
-- SELECT * FROM vw_reservas ORDER BY inicio;
-- SELECT * FROM disponibilidade WHERE espaco_id = 1 ORDER BY dia_semana;
-- SELECT * FROM reserva_recursos WHERE reserva_id = 2;
